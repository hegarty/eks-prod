locals {
  module_path    = "s3"
  module_version = "v1.1.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Daily Shopify product + inventory snapshots (hegarty/shop_backup,
# shop_docs ADR-0015). Retained across eks-lifecycle down.
#
# Object Lock (GOVERNANCE, 365 days) on every object version: a bad run or a
# leaked credential can add versions but can't delete or overwrite history.
# Governance, not compliance, so a human with s3:BypassGovernanceRetention can
# still clean up a mistake; nothing in the platform has that permission.
# Object Lock can only be enabled at bucket creation.
inputs = {
  bucket_name             = "commerce-intel-shop-backups-${include.root.locals.account_id}"
  versioning_enabled      = true
  force_destroy           = false
  deny_insecure_transport = true

  object_lock = {
    mode = "GOVERNANCE"
    days = 365
  }

  # Keep every daily snapshot (a few MB each); move them to a cheaper class
  # that still restores instantly after 90 days.
  lifecycle_rules = [
    {
      id      = "snapshot-tiering"
      enabled = true
      transitions = [
        { days = 90, storage_class = "GLACIER_IR" },
      ]
    }
  ]

  tags = {
    Environment = "prod"
    Project     = "commerce-intel"
    Purpose     = "shopify-backups"
  }
}
