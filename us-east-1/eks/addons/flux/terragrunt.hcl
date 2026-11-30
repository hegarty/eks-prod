locals {
  module_path    = "eks/addons/helm"
  module_version = "v1.0.0"

  # Pinned together: the operator chart/manifests version, and the Flux
  # distribution it installs. Flux 2.10.0 supports k8s 1.35-1.37. Bump both
  # deliberately; never use "2.x" or ":latest" here (an unreviewed Flux
  # upgrade would otherwise land on the next daily rebuild).
  operator_version = "0.62.1"
  flux_version     = "2.10.0"
}

dependency "cluster" {
  config_path = "../../cluster"
}

# The FluxInstance CRD comes from the operator chart.
dependencies {
  paths = ["../flux_operator"]
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# The FluxInstance: which Flux controllers run, and the ONE Git source the
# cluster syncs. Security model (shop_docs ADR-0013) - keep it this way:
#
# - The sync source is a PUBLIC repo over HTTPS with no pullSecret. There is
#   no Git credential in the cluster to leak.
# - image-reflector/image-automation controllers are NOT installed. Nothing
#   in the cluster can write to Git, so a compromised cluster cannot change
#   its own desired state.
# - helm-controller and notification-controller are left out as well
#   (Kustomize only; no inbound webhook receivers). Add one only with a
#   reason recorded in the ADR.
#
# On `down`: deleting a FluxInstance uninstalls Flux WITHOUT deleting what
# it deployed. Before this unit is destroyed, eks-lifecycle must delete the
# app Kustomizations (prune) and wait, or app load balancers are orphaned.
# Not needed while the GitOps repo deploys nothing; required before the
# first app that creates a load balancer (see ADR-0013).
inputs = {
  cluster_name     = dependency.cluster.outputs.cluster_name
  release_name     = "flux"
  repository       = "oci://ghcr.io/controlplaneio-fluxcd/charts"
  chart            = "flux-instance"
  chart_version    = local.operator_version
  namespace        = "flux-system"
  create_namespace = false

  helm_values = {
    instance = {
      distribution = {
        version  = local.flux_version
        registry = "ghcr.io/fluxcd"
        artifact = "oci://ghcr.io/controlplaneio-fluxcd/flux-operator-manifests:v${local.operator_version}"
      }

      components = [
        "source-controller",
        "kustomize-controller",
      ]

      cluster = {
        type          = "kubernetes"
        size          = "small"
        networkPolicy = true
        multitenant   = false
      }

      sync = {
        kind     = "GitRepository"
        url      = "https://github.com/hegarty/eks-prod-gitops.git"
        ref      = "refs/heads/main"
        path     = "clusters/eks-prod"
        interval = "1m"
        # No pullSecret, deliberately: the repo is public (ADR-0013).
      }
    }

    # Post-install/upgrade job that waits until the FluxInstance is Ready
    # (controllers up AND the first sync applied). Makes `helm wait` - and
    # therefore eks-lifecycle's add-on readiness - mean "Flux is syncing",
    # not just "a CR was created".
    healthcheck = {
      enabled = true
      timeout = "5m"
    }
  }
}
