locals {
  module_path    = "eks/rbac/cluster_read_only"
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

# Read-only access to Flux's objects for the eks-lifecycle read-only role
# (its access entry puts it in this group: ../../access_entries/
# automation_readonly). AmazonEKSViewPolicy covers built-in kinds only; the
# pipeline's apps stage reads these to wait until every Kustomization has
# applied the current revision, and the verify stage to check they're Ready.
#
# get/list/watch only, no Secrets (enforced by the module). Created with the
# cluster, gone with it; needs no node, only API access.
inputs = {
  cluster_name     = dependency.cluster.outputs.cluster_name
  cluster_endpoint = dependency.cluster.outputs["api-server-endpoint"]
  cluster_ca       = dependency.cluster.outputs["certificate-authority"][0]["data"]
  region           = include.root.locals.aws_region

  name  = "eks-lifecycle-flux-view"
  group = "eks-lifecycle:flux-view"
  rules = [
    { api_groups = ["kustomize.toolkit.fluxcd.io"], resources = ["kustomizations"] },
    { api_groups = ["source.toolkit.fluxcd.io"], resources = ["gitrepositories", "ocirepositories", "buckets"] },
    { api_groups = ["fluxcd.controlplane.io"], resources = ["fluxinstances", "fluxreports"] },
  ]
}
