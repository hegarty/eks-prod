locals {
  module_path    = "eks/addons/helm"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../cluster"
}

# storage_class has no outputs of its own (it's just a kubernetes_storage_class_v1
# resource) - a plain `dependency` block fails Terragrunt's output resolution for
# a zero-output target, so this is ordering-only via `dependencies`.
dependencies {
  paths = ["../../storage_class"]
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Self-hosted, not AMP/AMG — see docs/observability.md and ADR-009. Short
# local retention is a deliberate cost control, not an oversight.
inputs = {
  cluster_name     = dependency.cluster.outputs.cluster_name
  release_name     = "kube-prometheus-stack"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  chart_version    = "66.3.1"
  namespace        = "observability"
  create_namespace = true
  timeout_seconds  = 900

  helm_values = {
    prometheus = {
      prometheusSpec = {
        retention = "3d"
        # Startup replays the WAL from the persistent volume (it now survives
        # every teardown - eks/storage/static_pvs), which spikes memory well
        # above steady state: at 1Gi it was OOMKilled on the first
        # pipeline-driven rebuild (2026-11-30, caught by VerifyUp).
        resources = {
          requests = { cpu = "100m", memory = "1Gi" }
          limits   = { memory = "2Gi" }
        }
        storageSpec = {
          volumeClaimTemplate = {
            spec = {
              storageClassName = "ebs-static" # persistent EBS via eks/storage/static_pvs (no-provisioner class)
              accessModes      = ["ReadWriteOnce"]
              resources        = { requests = { storage = "10Gi" } }
            }
          }
        }
      }
    }

    alertmanager = {
      enabled = true
      alertmanagerSpec = {
        resources = { requests = { cpu = "10m", memory = "32Mi" } }
      }
    }

    grafana = {
      enabled = true
      # No adminPassword here — populated from a manually-created k8s Secret
      # (see docs/deployment.md), never committed to Git.
      admin = {
        existingSecret = "grafana-admin-credentials"
        userKey        = "admin-user"
        passwordKey    = "admin-password"
      }
      persistence = {
        enabled          = true
        storageClassName = "ebs-static" # persistent EBS via eks/storage/static_pvs (no-provisioner class)
        size             = "2Gi"
      }
      resources = {
        requests = { cpu = "25m", memory = "128Mi" }
        limits   = { memory = "256Mi" }
      }
      additionalDataSources = [
        {
          name   = "Loki"
          type   = "loki"
          url    = "http://loki-gateway.observability.svc.cluster.local"
          access = "proxy"
        },
        {
          name   = "Tempo"
          type   = "tempo"
          url    = "http://tempo.observability.svc.cluster.local:3100"
          access = "proxy"
        },
      ]
    }

    kubeControllerManager = { enabled = false } # not reachable on EKS (managed control plane)
    kubeScheduler         = { enabled = false }
    kubeEtcd              = { enabled = false }

    nodeExporter = {
      resources = { requests = { cpu = "25m", memory = "32Mi" } }
    }

    kubeStateMetrics = {
      resources = { requests = { cpu = "25m", memory = "64Mi" } }
    }

    # Karpenter observability lives here rather than in addons/karpenter:
    # the ServiceMonitor CRD comes from this chart, and Karpenter applies
    # earlier in the graph — enabling the Karpenter chart's own
    # serviceMonitor would fail on a fresh bring-up. A ServiceMonitor with
    # no matching Service yet is harmless.
    #
    # The chart renders extraManifests through Helm `tpl`, so the dashboard
    # JSON must never contain "{{" — series names use Grafana's
    # ${__field.labels.X} display names instead of {{label}} legendFormat.
    extraManifests = [
      {
        apiVersion = "monitoring.coreos.com/v1"
        kind       = "ServiceMonitor"
        metadata = {
          name      = "karpenter"
          namespace = "observability"
          # Prometheus' serviceMonitorSelector only matches this label.
          labels = { release = "kube-prometheus-stack" }
        }
        spec = {
          namespaceSelector = { matchNames = ["kube-system"] }
          selector = {
            matchLabels = {
              "app.kubernetes.io/name"     = "karpenter"
              "app.kubernetes.io/instance" = "karpenter"
            }
          }
          endpoints = [{ port = "http-metrics", interval = "30s" }]
        }
      },
      {
        # Flux Operator (addons/flux_operator): flux_resource_info for every
        # Flux object - the basis for a "Kustomization not Ready" alert.
        apiVersion = "monitoring.coreos.com/v1"
        kind       = "ServiceMonitor"
        metadata = {
          name      = "flux-operator"
          namespace = "observability"
          labels    = { release = "kube-prometheus-stack" }
        }
        spec = {
          namespaceSelector = { matchNames = ["flux-system"] }
          selector = {
            matchLabels = {
              "app.kubernetes.io/name"     = "flux-operator"
              "app.kubernetes.io/instance" = "flux-operator"
            }
          }
          endpoints = [{ port = "http", interval = "60s" }]
        }
      },
      {
        apiVersion = "v1"
        kind       = "ConfigMap"
        metadata = {
          name      = "grafana-dashboard-karpenter"
          namespace = "observability"
          # Picked up by the Grafana dashboard sidecar (watches all namespaces).
          labels = { grafana_dashboard = "1" }
        }
        data = {
          # Terragrunt hands inputs to Terraform as HCL expressions, so a raw
          # Grafana "${var}" would be parsed as a Terraform interpolation.
          # Escape every "${" to "$${" so Terraform yields the original "${"
          # back. HCL only unescapes a "$${" sequence, so below "$${" is the
          # literal "${" and "$$${" is the literal "$${" (verified with
          # `terragrunt render-json` + `terraform show -json` on the plan).
          "karpenter.json" = replace(file("${get_terragrunt_dir()}/dashboards/karpenter.json"), "$${", "$$${")
        }
      },
    ]
  }
}
