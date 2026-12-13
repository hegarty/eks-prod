locals {
  module_path    = "eks/addons/helm"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../cluster"
}

# Ordering only: the Pod Identity association must exist before the agent
# pods start (credentials are resolved at pod start - pods started earlier
# would need a restart), and Loki must be up to accept pushes.
dependencies {
  paths = ["../../logging/pod_identity/otel_agent", "../loki"]
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Per-node log agent (DaemonSet): tails every container's log file on its
# node (/var/log/pods), enriches each line with Kubernetes metadata, and
# ships it to BOTH Loki (fast in-cluster queries, 72h) and CloudWatch Logs
# (durable, 30d, survives `eks-lifecycle down`).
#
# Separate release from addons/otel_collector on purpose: that one is a
# single-replica Deployment (OTLP gateway + Kubernetes Events, which must
# be watched exactly once). Log tailing has to run on every node.
#
# Escaping: Terragrunt hands inputs to Terraform as HCL, so a literal
# "${env:X}" for the collector must be written "$$${env:X}" here (HCL only
# unescapes a "$${" sequence; this survives both passes as "${env:X}").
inputs = {
  cluster_name     = dependency.cluster.outputs.cluster_name
  release_name     = "otel-agent"
  repository       = "https://open-telemetry.github.io/opentelemetry-helm-charts"
  chart            = "opentelemetry-collector"
  chart_version    = "0.108.0"
  namespace        = "observability"
  create_namespace = true

  helm_values = {
    mode = "daemonset"

    # contrib: filelog, k8sattributes and awscloudwatchlogs aren't in core.
    image = {
      repository = "otel/opentelemetry-collector-contrib"
    }

    # Pod Identity binds IAM to this exact name (logging/pod_identity/otel_agent).
    serviceAccount = {
      create = true
      name   = "otel-agent"
    }

    presets = {
      # filelog receiver on /var/log/pods/*, CRI parsing, multi-line
      # recombine. storeCheckpoints keeps read offsets in a hostPath, so an
      # agent restart resumes where it left off (no gap, no re-send).
      # The agent's own logs are excluded by the chart (avoids a feedback
      # loop when an exporter is failing).
      logsCollection = {
        enabled          = true
        storeCheckpoints = true
      }
      # Adds k8s.namespace.name, k8s.pod.name, k8s.deployment.name,
      # k8s.node.name, etc. Watches only this node's pods.
      kubernetesAttributes = {
        enabled = true
      }
    }

    # Receive-only ports aren't needed: this agent only tails files. Keeps
    # the DaemonSet from claiming hostPorts on every node.
    ports = {
      otlp           = { enabled = false }
      otlp-http      = { enabled = false }
      jaeger-compact = { enabled = false }
      jaeger-thrift  = { enabled = false }
      jaeger-grpc    = { enabled = false }
      zipkin         = { enabled = false }
    }

    # A per-node agent must never be the pod the scheduler evicts to make
    # room: on a nearly full node the AWS Load Balancer Controller
    # (system-cluster-critical) preempted it and failed VerifyUp
    # (2026-12-12). system-node-critical outranks it, as for kube-proxy
    # and the CNI.
    priorityClassName = "system-node-critical"

    resources = {
      requests = { cpu = "25m", memory = "64Mi" }
      limits   = { memory = "256Mi" }
    }

    config = {
      # Drop the chart's default trace/metric receivers and pipelines.
      receivers = {
        jaeger     = null
        zipkin     = null
        otlp       = null
        prometheus = null
      }

      processors = {
        "resource/cluster" = {
          attributes = [
            { key = "k8s.cluster.name", value = "eks-prod", action = "upsert" },
          ]
        }
        # Loki's OTLP ingest takes the service_name label from service.name
        # and nothing sets it for plain stdout logs, so every line would be
        # "unknown_service". Derive it from the owning workload (most to
        # least specific); an app that sets service.name itself (OTLP) wins.
        "transform/service_name" = {
          error_mode = "ignore"
          log_statements = [
            {
              context = "resource"
              statements = [
                "set(attributes[\"service.name\"], attributes[\"k8s.deployment.name\"]) where attributes[\"service.name\"] == nil and attributes[\"k8s.deployment.name\"] != nil",
                "set(attributes[\"service.name\"], attributes[\"k8s.statefulset.name\"]) where attributes[\"service.name\"] == nil and attributes[\"k8s.statefulset.name\"] != nil",
                "set(attributes[\"service.name\"], attributes[\"k8s.daemonset.name\"]) where attributes[\"service.name\"] == nil and attributes[\"k8s.daemonset.name\"] != nil",
                "set(attributes[\"service.name\"], attributes[\"k8s.cronjob.name\"]) where attributes[\"service.name\"] == nil and attributes[\"k8s.cronjob.name\"] != nil",
                "set(attributes[\"service.name\"], attributes[\"k8s.job.name\"]) where attributes[\"service.name\"] == nil and attributes[\"k8s.job.name\"] != nil",
                "set(attributes[\"service.name\"], attributes[\"k8s.container.name\"]) where attributes[\"service.name\"] == nil and attributes[\"k8s.container.name\"] != nil",
              ]
            },
          ]
        }
      }

      exporters = {
        # Loki 3 native OTLP ingestion (the gateway routes /otlp/v1/logs).
        # Resource attributes like k8s.namespace.name become index labels
        # (k8s_namespace_name); the rest is structured metadata.
        "otlphttp/loki" = {
          endpoint = "http://loki-gateway.observability.svc.cluster.local/otlp"
        }
        # One stream per node: the exporter can't route per pod, and a
        # per-node stream keeps each agent the only writer of its stream.
        "awscloudwatchlogs/containers" = {
          region          = "us-east-1"
          log_group_name  = "/aws/eks/eks-prod/containers"
          log_stream_name = "$$${env:K8S_NODE_NAME}"
          sending_queue   = { queue_size = 1000 }
        }
      }

      service = {
        pipelines = {
          # receivers: filelog is appended by the logsCollection preset;
          # processors: k8sattributes is prepended by the preset.
          logs = {
            receivers  = []
            processors = ["memory_limiter", "resource/cluster", "transform/service_name", "batch"]
            exporters  = ["otlphttp/loki", "awscloudwatchlogs/containers"]
          }
          metrics = null
          traces  = null
        }
      }
    }
  }
}
