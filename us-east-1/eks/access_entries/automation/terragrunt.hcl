locals {
  module_path    = "eks/access_entries/users"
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

# Cluster-admin access for the eks-lifecycle CodeBuild role that runs the
# platform up/down stages (hegarty/eks-lifecycle infra/). Every unit that
# talks to the Kubernetes API is ordered after this (eks-lifecycle
# lifecycle.yaml), exactly as for access_entries/users, so a pipeline-driven
# `up` has API access at the same point a laptop-driven one does.
#
# The role is created by eks-lifecycle's own Terraform (not this repo) and
# must exist before this applies.
inputs = {
  cluster_name = dependency.cluster.outputs.cluster_name

  principal_arn     = "arn:aws:iam::868150784168:role/eks-lifecycle-platform"
  policy_arn        = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
  access_scope_type = "cluster"
}
