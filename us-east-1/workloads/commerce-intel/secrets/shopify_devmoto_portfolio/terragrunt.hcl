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

# Empty shell for the "DevMoto-ProductPortfolio" Dev Dashboard app's client
# credentials, {"client_id": "...", "client_secret": "..."}, set out-of-band
# and never through Terraform. shop_product_portfolio's sync exchanges them
# for a 24-hour Admin API token on every run (client credentials grant, as
# shop_backup does). The app must hold exactly read_products, read_inventory
# and read_locations: the sync refuses to run if it was granted any write_
# scope (shop_product_portfolio ADR-0004).
#
# The secret was created by hand on 2026-12-06; adopt it once with:
#   terragrunt import aws_secretsmanager_secret.this commerce-intel/shopify/devmoto-portfolio
inputs = {
  name        = "commerce-intel/shopify/devmoto-portfolio"
  description = "shop_product_portfolio: DevMoto-ProductPortfolio app client ID + secret (read-only scopes) for tenant devmoto. Populated out-of-band."
}
