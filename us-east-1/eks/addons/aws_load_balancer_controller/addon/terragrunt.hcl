locals {
  module_path    = "eks/addons/helm"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../cluster"
}

dependency "vpc" {
  config_path = "../../../../networking/vpc"
}

dependencies {
  paths = ["../role"]
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# TargetGroupBinding only (see ../role). Cilium overlay networking means the
# EKS control plane can't reach pod-IP webhooks (same as cert-manager): the
# controller's webhooks run on the node network, on ports nothing else on a
# node uses (webhook 10261, metrics 8085, health 61779).
inputs = {
  cluster_name  = dependency.cluster.outputs.cluster_name
  release_name  = "aws-load-balancer-controller"
  repository    = "https://aws.github.io/eks-charts"
  chart         = "aws-load-balancer-controller"
  chart_version = "3.7.1"
  namespace     = "kube-system"

  helm_values = {
    clusterName  = dependency.cluster.outputs.cluster_name
    region       = include.root.locals.aws_region
    vpcId        = dependency.vpc.outputs.vpc_id
    replicaCount = 2

    serviceAccount = {
      create = true
      name   = "aws-load-balancer-controller"
    }

    hostNetwork     = true
    webhookBindPort = 10261
    metricsBindAddr = ":8085"

    # No load balancers from Services or Ingresses in this cluster: the only
    # public edge is the Terraform-owned ALB.
    enableServiceMutatorWebhook = false
    createIngressClassResource  = false

    resources = {
      requests = { cpu = "20m", memory = "64Mi" }
      limits   = { memory = "256Mi" }
    }
  }
}
