locals {
  module_path    = "secrets-manager"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Grafana admin credentials, kept OUTSIDE the cluster so a rebuild can
# restore them unattended (eks/addons/observability_namespace re-creates
# the `grafana-admin-credentials` Secret from this on every `up`). Retained
# across eks-lifecycle `down`.
#
# Value: JSON {"admin-user": "...", "admin-password": "..."} - the keys
# become the Kubernetes Secret's data keys, which kube_prometheus_stack's
# grafana.admin.{userKey,passwordKey} reference. Populated out-of-band (never
# in Git) - initially migrated from the hand-made Kubernetes Secret, so
# Grafana's persisted database (EBS volume "grafana") keeps accepting it.
inputs = {
  name        = "eks-prod/grafana-admin"
  description = "Grafana admin credentials for eks-prod (JSON: admin-user, admin-password). Populated out-of-band."
}
