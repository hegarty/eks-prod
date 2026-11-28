locals {
  module_path    = "eks/addons/helm"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../cluster"
}

# Ordering only: Pod Identity association before the pod starts (creds are
# resolved at pod start), Loki up before we push to it.
dependencies {
  paths = ["../../logging/pod_identity/otel_collector", "../loki"]
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Cluster-level collector (single-replica Deployment):
# - OTLP gateway for shop_ingestor/shop_analytics/shop_notifier, fanning out
#   to Tempo (traces), Loki (logs), and Prometheus (metrics, via a scraped
#   /metrics endpoint rather than remote_write).
# - Kubernetes Events watcher (k8sobjects), shipped to Loki and to
#   CloudWatch /aws/eks/eks-prod/events. Events must be watched exactly
#   once, which is why this stays at ONE replica - a second replica would
#   duplicate every event. Container log tailing is the per-node
#   addons/otel_agent DaemonSet, not this.
#
# Escaping: Terragrunt hands inputs to Terraform as HCL, so a literal
# "${...}" for the collector would be written "$$${...}" (see otel_agent).
inputs = {
  cluster_name     = dependency.cluster.outputs.cluster_name
  release_name     = "otel-collector"
  repository       = "https://open-telemetry.github.io/opentelemetry-helm-charts"
  chart            = "opentelemetry-collector"
  chart_version    = "0.108.0"
  namespace        = "observability"
  create_namespace = true

  helm_values = {
    mode         = "deployment"
    replicaCount = 1

    # No default - this chart stopped shipping one. k8sobjects and
    # awscloudwatchlogs only exist in the contrib distribution, not core.
    image = {
      repository = "otel/opentelemetry-collector-contrib"
    }

    # Pod Identity binds IAM to this exact name (logging/pod_identity/otel_collector).
    serviceAccount = {
      create = true
      name   = "otel-collector"
    }

    presets = {
      # k8sobjects receiver watching events.k8s.io Events, plus the
      # ClusterRole to list/watch them. The preset appends k8sobjects to the
      # pipeline named exactly "logs" - which is why the events pipeline
      # below is "logs" and app OTLP logs moved to "logs/otlp".
      kubernetesEvents = { enabled = true }
    }

    resources = {
      requests = { cpu = "50m", memory = "128Mi" }
      limits   = { memory = "256Mi" }
    }

    ports = {
      metrics = { enabled = true, containerPort = 8889, servicePort = 8889 }
    }

    config = {
      receivers = {
        otlp = {
          protocols = {
            grpc = { endpoint = "0.0.0.0:4317" }
            http = { endpoint = "0.0.0.0:4318" }
          }
        }
      }
      processors = {
        batch = {}
        # Label events so they're one selector away in Loki
        # ({service_name="k8s-events"}) and distinguishable in CloudWatch.
        "resource/events" = {
          attributes = [
            { key = "service.name", value = "k8s-events", action = "upsert" },
            { key = "k8s.cluster.name", value = "eks-prod", action = "upsert" },
          ]
        }
        # Each event carries the full Event object, including
        # metadata.managedFields (server-side-apply bookkeeping nobody
        # queries) - a large share of every record's bytes, and CloudWatch
        # bills per GB ingested.
        "transform/events" = {
          error_mode = "ignore"
          log_statements = [
            {
              context    = "log"
              statements = ["delete_key(body[\"object\"][\"metadata\"], \"managedFields\") where body[\"object\"] != nil"]
            },
          ]
        }
      }
      exporters = {
        "otlp/tempo" = {
          endpoint = "tempo.observability.svc.cluster.local:4317"
          tls      = { insecure = true }
        }
        # Loki 3 native OTLP ingestion (replaces the deprecated "loki"
        # exporter; the gateway routes /otlp/v1/logs).
        "otlphttp/loki" = {
          endpoint = "http://loki-gateway.observability.svc.cluster.local/otlp"
        }
        "awscloudwatchlogs/events" = {
          region          = "us-east-1"
          log_group_name  = "/aws/eks/eks-prod/events"
          log_stream_name = "k8s-events"
          sending_queue   = { queue_size = 1000 }
        }
        "prometheus" = {
          endpoint = "0.0.0.0:8889"
        }
      }
      service = {
        pipelines = {
          traces = {
            receivers  = ["otlp"]
            processors = ["batch"]
            exporters  = ["otlp/tempo"]
          }
          # Kubernetes Events only (k8sobjects appended by the preset).
          logs = {
            receivers  = []
            processors = ["memory_limiter", "resource/events", "transform/events", "batch"]
            exporters  = ["otlphttp/loki", "awscloudwatchlogs/events"]
          }
          # Logs apps push over OTLP. Loki only for now: their stdout is
          # already in CloudWatch via otel_agent.
          "logs/otlp" = {
            receivers  = ["otlp"]
            processors = ["batch"]
            exporters  = ["otlphttp/loki"]
          }
          metrics = {
            receivers  = ["otlp"]
            processors = ["batch"]
            exporters  = ["prometheus"]
          }
        }
      }
    }
  }
}
