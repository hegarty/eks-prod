locals {
  module_path    = "eks/namespace_with_secrets"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../cluster"
}

dependency "grafana_admin_secret" {
  config_path = "../../persistent/grafana_admin_secret"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Owns the `observability` namespace and the Secrets that used to be created
# by hand (`kubectl create secret generic grafana-admin-credentials ...`),
# which a cluster rebuild would otherwise lose - leaving Grafana unable to
# start and kube_prometheus_stack's Helm install timing out.
#
# Every Helm release in `observability` depends on this unit (lifecycle.yaml),
# so on `up` the namespace + Secret exist first, and on `down` the releases
# are uninstalled before the namespace is deleted.
inputs = {
  cluster_name = dependency.cluster.outputs.cluster_name
  namespace    = "observability"

  secrets = {
    "grafana-admin-credentials" = {
      secrets_manager_secret_id = dependency.grafana_admin_secret.outputs.secret_arn
    }
  }
}
