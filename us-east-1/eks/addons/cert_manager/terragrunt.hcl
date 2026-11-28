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

inputs = {
  cluster_name     = dependency.cluster.outputs.cluster_name
  release_name     = "cert-manager"
  repository       = "https://charts.jetstack.io"
  chart            = "cert-manager"
  chart_version    = "v1.16.2"
  namespace        = "cert-manager"
  create_namespace = true

  helm_values = {
    installCRDs = true
    resources = {
      requests = { cpu = "25m", memory = "64Mi" }
      limits   = { memory = "128Mi" }
    }
    webhook = {
      resources = { requests = { cpu = "10m", memory = "32Mi" } }

      # Cilium runs in overlay mode here (pod IPs 10.244.0.0/16), and the
      # EKS-managed control plane is outside the overlay: the API server
      # cannot reach a webhook on a pod IP. cert-manager's post-install
      # startupapicheck then fails (BackoffLimitExceeded) and atomic rolls
      # the release back. It only ever worked because cert_manager used to
      # install BEFORE Cilium (lexical order) and kept VPC-CNI pod IPs; now
      # every addon is explicitly ordered after Cilium (eks-lifecycle runs
      # in parallel). Host networking puts the webhook on the node IP,
      # which the control plane can reach via the cluster security group.
      # Port 10260, not the chart default 10250: that's the kubelet's.
      hostNetwork = true
      securePort  = 10260
    }
    cainjector = {
      resources = { requests = { cpu = "10m", memory = "64Mi" } }
    }
  }
}
