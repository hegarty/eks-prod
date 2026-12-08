locals {
  module_path    = "eks/access_entries/users"
  module_version = "v1.1.0"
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

# Read-only (AmazonEKSViewPolicy) access for the eks-lifecycle CodeBuild
# role that runs the pipelines' verify stages (hegarty/eks-lifecycle infra/).
#
# The role is created by eks-lifecycle's own Terraform (not this repo) and
# must exist before this applies.
inputs = {
  cluster_name = dependency.cluster.outputs.cluster_name

  principal_arn     = "arn:aws:iam::868150784168:role/eks-lifecycle-readonly"
  policy_arn        = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"
  access_scope_type = "cluster"

  # AmazonEKSViewPolicy doesn't cover custom resources. This group is bound
  # to read-only access on Flux's kinds by ../../rbac/flux_view, so the
  # pipeline's apps stage can wait for Flux to converge.
  kubernetes_groups = ["eks-lifecycle:flux-view"]
}
