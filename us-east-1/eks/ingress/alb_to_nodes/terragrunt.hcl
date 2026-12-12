locals {
  module_path    = "networking/sg_ingress_rules"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../cluster"
}

dependency "node_sg" {
  config_path = "../../security_groups"
}

dependency "edge" {
  config_path = "../../../workloads/identity/edge"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Admits the persistent public ALB (workloads/identity/edge) to the
# Kubernetes NodePort range on BOTH security groups EKS nodes carry: the
# EKS-managed cluster SG (system node group, and Karpenter nodes) and this
# repo's narrow node SG (Karpenter nodes). Source is the ALB's SG only - not
# a CIDR. DISPOSABLE: the node SGs die with the cluster, so this is
# destroyed on `down` and re-created on `up`; the ALB SG it references stays.
inputs = {
  security_group_ids       = [dependency.cluster.outputs.cluster_security_group_id, dependency.node_sg.outputs.id]
  source_security_group_id = dependency.edge.outputs.security_group_id
  from_port                = 30000
  to_port                  = 32767
  description              = "devmoto-edge ALB to NodePorts (TargetGroupBinding instance targets)"
}
