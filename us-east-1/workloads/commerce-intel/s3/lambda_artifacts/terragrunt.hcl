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

# Lambda deployment zips, keyed <repo>/<commit>/<file> (shop_backup's
# `make publish` never overwrites a key). A function unit pins the key, so
# deploying is a reviewed change in this repo. Retained: functions here run
# while the cluster is down.
inputs = {
  bucket_name             = "commerce-intel-lambda-artifacts-${include.root.locals.account_id}"
  versioning_enabled      = true
  force_destroy           = false
  deny_insecure_transport = true

  tags = {
    Environment = "prod"
    Project     = "commerce-intel"
    Purpose     = "lambda-artifacts"
  }
}
