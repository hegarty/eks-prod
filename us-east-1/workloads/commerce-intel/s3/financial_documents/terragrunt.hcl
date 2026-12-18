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

# Supplier invoices, proformas and quotes uploaded to Product Portfolio
# (shop_product_portfolio ADR 0009; shop_docs ADR-0020, owner decision B10).
# Retained across eks-lifecycle down.
#
# Objects are content-addressed (<tenant>/documents/sha256/<hash>) and written
# with If-None-Match: *, so the app never overwrites one. Object Lock
# (GOVERNANCE, 2 years) makes that a bucket guarantee too: financial source
# documents can't be deleted or replaced by the app, a bug or a leaked
# credential. Governance, not compliance, so a human with
# s3:BypassGovernanceRetention can still remove a mistaken upload; nothing in
# the platform has that permission. There is no expiry rule: B10 is "at least
# two years, no automatic deletion". Object Lock can only be enabled at
# bucket creation.
inputs = {
  bucket_name             = "commerce-intel-financial-documents-${include.root.locals.account_id}"
  versioning_enabled      = true
  force_destroy           = false
  deny_insecure_transport = true

  object_lock = {
    mode = "GOVERNANCE"
    days = 730
  }

  # Documents are read during review (days), then rarely. Glacier Instant
  # Retrieval still serves the original download immediately.
  lifecycle_rules = [
    {
      id      = "document-tiering"
      enabled = true
      transitions = [
        { days = 180, storage_class = "GLACIER_IR" },
      ]
    }
  ]

  tags = {
    Environment = "prod"
    Project     = "commerce-intel"
    Purpose     = "financial-documents"
  }
}
