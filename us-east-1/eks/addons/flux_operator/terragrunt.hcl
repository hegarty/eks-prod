locals {
  module_path    = "eks/addons/helm"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../cluster"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Flux Operator: installs and manages Flux itself from the FluxInstance in
# ../flux. Flux is the application deploy path for this cluster: it syncs
# hegarty/eks-prod-gitops (public, read-only, no credential). See
# shop_docs ADR-0013 and eks-lifecycle ADR.md "application deployment moves
# out". This tool (eks-lifecycle) owns Flux's install; Flux owns the apps.
#
# Ordering lives in eks-lifecycle's lifecycle.yaml (after Cilium, like
# every in-cluster add-on). Flux needs no AWS credentials, so no Pod
# Identity association.
inputs = {
  cluster_name     = dependency.cluster.outputs.cluster_name
  release_name     = "flux-operator"
  repository       = "oci://ghcr.io/controlplaneio-fluxcd/charts"
  chart            = "flux-operator"
  chart_version    = "0.62.1"
  namespace        = "flux-system"
  create_namespace = true

  helm_values = {
    resources = {
      requests = { cpu = "50m", memory = "64Mi" }
      limits   = { memory = "512Mi" }
    }

    # The operator's web UI can trigger reconciles/suspends by impersonation.
    # Nothing needs it yet; `kubectl`/`flux` cover operations. Off until
    # there's a reason (and an authn story) to expose it.
    web = { enabled = false }

    # Metrics: the operator exports flux_resource_info for every Flux object
    # (ready, suspended, revision). Its ServiceMonitor lives in
    # addons/kube_prometheus_stack (extraManifests), not here: the CRD comes
    # from that chart, and this add-on doesn't wait for it - same reasoning
    # as Karpenter's.
    serviceMonitor = { create = false }
  }
}
