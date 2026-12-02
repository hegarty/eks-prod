locals {
  module_path    = "secrets-manager"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Empty shell for the "DevMoto-BackUps" Dev Dashboard app's client
# credentials, {"client_id": "...", "client_secret": "..."}, set out-of-band
# and never through Terraform. shop_backup exchanges them for a 24-hour Admin
# API token on every run (client credentials grant).
#
# The secret was created by hand on 2026-12-01; adopt it once with:
#   terragrunt import aws_secretsmanager_secret.this commerce-intel/shopify/devmoto-backup
inputs = {
  name        = "commerce-intel/shopify/devmoto-backup"
  description = "shop_backup: DevMoto-BackUps app client ID + secret for tenant devmoto. Populated out-of-band."
}
