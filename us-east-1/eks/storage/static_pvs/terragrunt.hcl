locals {
  module_path    = "eks/static_persistent_volumes"
  module_version = "v1.1.0"

  # PV name (= key in persistent/ebs_volumes) -> the PVC each workload
  # creates. These names are fixed by the charts (StatefulSet
  # volumeClaimTemplates, or the chart's own PVC for Grafana); if a chart
  # bump or a release rename changes one, the PVC stops matching, a NEW
  # empty volume gets provisioned instead, and the old data sits unbound.
  # After any such change, confirm `kubectl get pvc -A` shows these PVs.
  claims = {
    "redpanda-datadir-0" = { namespace = "redpanda", name = "datadir-redpanda-0" }
    "loki-storage-0"     = { namespace = "observability", name = "storage-loki-0" }
    "tempo-storage-0"    = { namespace = "observability", name = "storage-tempo-0" }
    "prometheus-db-0"    = { namespace = "observability", name = "prometheus-kube-prometheus-stack-prometheus-db-prometheus-kube-prometheus-stack-prometheus-0" }
    "grafana"            = { namespace = "observability", name = "kube-prometheus-stack-grafana" }
  }
}

dependency "cluster" {
  config_path = "../../cluster"
}

dependency "ebs_volumes" {
  config_path = "../../persistent/ebs_volumes"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Re-attaches each rebuilt cluster to the persistent EBS volumes: one static
# PersistentVolume per volume, pre-bound to the PVC its workload will
# create. Must apply BEFORE those workloads (lifecycle.yaml orders it) - if a
# workload's PVC appears first, the gp3 StorageClass dynamically provisions
# an empty volume instead. Reclaim policy Retain: destroying this unit or
# the PVCs never touches the EBS volumes.
inputs = {
  cluster_name = dependency.cluster.outputs.cluster_name

  volumes = {
    for pv, claim in local.claims : pv => {
      volume_id          = dependency.ebs_volumes.outputs.volume_ids[pv]
      availability_zone  = dependency.ebs_volumes.outputs.availability_zones[pv]
      size_gb            = dependency.ebs_volumes.outputs.sizes_gb[pv]
      claim_namespace    = claim.namespace
      claim_name         = claim.name
    }
  }

  # The module creates this kubernetes.io/no-provisioner class and puts the
  # PVs in it. Every workload above must request it too (redpanda, loki,
  # tempo, kube_prometheus_stack set storageClass(Name) = "ebs-static").
  # Never point them back at gp3: a provisioning class lets the scheduler
  # pick a zone the volume isn't in (see the module's main.tf).
  storage_class_name = "ebs-static"

  labels = {
    "eks-prod/persistent" = "true"
  }
}
