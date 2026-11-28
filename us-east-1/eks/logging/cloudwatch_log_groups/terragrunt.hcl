locals {
  module_path    = "cloudwatch/log_groups"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# CloudWatch is the durable copy of cluster logs; Loki (addons/loki) is the
# fast, short-lived in-cluster copy. These groups are deliberately
# independent of the cluster: no dependency on eks/cluster (the name is a
# literal), and eks-lifecycle retains this unit on `down` - so logs from a
# torn-down cluster are still here the next morning, which is the point.
#
# Writers: addons/otel_agent (containers, one stream per node) and
# addons/otel_collector (events). Each gets write access to only its own
# group via logging/pod_identity/*.
inputs = {
  log_groups = {
    # Every container's stdout/stderr, from every node.
    "/aws/eks/eks-prod/containers" = { retention_in_days = 30 }
    # Kubernetes Events (scheduling, evictions, Karpenter disruption, OOM...).
    # The API server only keeps these ~1h; this is the long-term record.
    "/aws/eks/eks-prod/events" = { retention_in_days = 30 }
  }

  tags = {
    cluster = "eks-prod"
  }
}
