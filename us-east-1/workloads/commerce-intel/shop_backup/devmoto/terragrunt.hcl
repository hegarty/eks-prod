locals {
  module_path    = "shop_backup"
  module_version = "v1.0.0"

  # The build to run: a key written by `make publish` in hegarty/shop_backup.
  # Changing it deploys that commit.
  artifact_key = "shop_backup/REPLACE_WITH_COMMIT/backup.zip"
}

dependency "backups" {
  config_path = "../../s3/shop_backups"
}

dependency "artifacts" {
  config_path = "../../s3/lambda_artifacts"
}

dependency "credentials" {
  config_path = "../../secrets/shopify_devmoto_backup"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Daily product + inventory backup for tenant devmoto (shop_docs ADR-0015):
# EventBridge Scheduler → Lambda (outside the VPC) → s3/shop_backups.
# Retained across eks-lifecycle down, so backups continue while the cluster
# is torn down.
inputs = {
  name   = "shop-backup-devmoto"
  tenant = "devmoto"
  shop   = "zd40pu-rd.myshopify.com"

  credentials_secret_arn = dependency.credentials.outputs.secret_arn
  backup_bucket_arn      = dependency.backups.outputs.bucket_arn
  backup_bucket_name     = dependency.backups.outputs.bucket_name
  artifact_bucket_name   = dependency.artifacts.outputs.bucket_name
  artifact_key           = local.artifact_key

  # 03:00 store time, before the day's trading.
  schedule_expression = "cron(0 3 * * ? *)"
  schedule_timezone   = "America/New_York"

  tags = {
    Environment = "prod"
    Project     = "commerce-intel"
    Purpose     = "shopify-backups"
  }
}
