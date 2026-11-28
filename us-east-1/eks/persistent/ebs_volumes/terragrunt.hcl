locals {
  module_path    = "ebs/persistent_volumes"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Data volumes for the cluster's stateful workloads, owned here so they
# OUTLIVE the cluster: eks-lifecycle `down` destroys the cluster and keeps
# these (foundation/retain in lifecycle.yaml, plus prevent_destroy in the
# module). On `up`, eks/storage/static_pvs points fresh PersistentVolumes
# at these IDs, pre-bound to the PVCs each chart creates, so every workload
# re-attaches to its existing data.
#
# All five were originally created by the EBS CSI driver (dynamic PVCs) and
# adopted into this state with `terragrunt import` on 2026-11-28 - hence
# encrypted = false (changing it would force replacement = data loss).
# Safety snapshots taken before adoption are tagged
# purpose=eks-lifecycle-pre-automation-safety.
#
# All in us-east-1a: EBS is zonal, so these workloads can only ever run on
# nodes in us-east-1a. Keys are the PV names used by static_pvs.
inputs = {
  volumes = {
    "redpanda-datadir-0" = {
      availability_zone = "us-east-1a"
      size_gb           = 20
      encrypted         = false
    }
    "loki-storage-0" = {
      availability_zone = "us-east-1a"
      size_gb           = 10
      encrypted         = false
    }
    "tempo-storage-0" = {
      availability_zone = "us-east-1a"
      size_gb           = 10
      encrypted         = false
    }
    "prometheus-db-0" = {
      availability_zone = "us-east-1a"
      size_gb           = 10
      encrypted         = false
    }
    "grafana" = {
      availability_zone = "us-east-1a"
      size_gb           = 2
      encrypted         = false
    }
  }

  tags = {
    cluster    = "eks-prod"
    persistent = "true"
    # Kept from the CSI-provisioned original; harmless, and keeps the volume
    # inside the EBS CSI driver's tag-scoped IAM conditions.
    "ebs.csi.aws.com/cluster" = "true"
  }
}
