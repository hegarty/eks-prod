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

# Empty shell for shop_ingestor's own Shopify app's client credentials,
# {"client_id": "...", "client_secret": "..."}, set out-of-band and never
# through Terraform. The ingestor exchanges them for a short-lived Admin API
# token (client credentials grant) and verifies webhooks with the client
# secret. The app must hold read_orders (plus protected customer data
# access) and no write_ scope: the ingestor refuses to start otherwise.
#
# The secret was created by hand on 2026-12-29; adopt it once with:
#   terragrunt import aws_secretsmanager_secret.this commerce-intel/shopify/devmoto/ingestor
inputs = {
  name        = "commerce-intel/shopify/devmoto/ingestor"
  description = "shop_ingestor: its own Shopify app's client ID + secret (read_orders) for tenant devmoto. Populated out-of-band."
}
