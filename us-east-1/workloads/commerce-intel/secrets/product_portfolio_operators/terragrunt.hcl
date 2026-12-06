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

# Empty shell for Product Portfolio's operator list, set out-of-band:
#   {"session_key": "<base64, >= 32 random bytes>",
#    "operators": [{"id": "...", "name": "...", "password_hash": "<bcrypt>",
#                   "roles": ["viewer" | "sku_reserver" | "supplier_editor" | "admin"]}]}
# Hashes come from `go run ./cmd/hashpw` in shop_product_portfolio. Removing
# an operator revokes their sessions; rotating session_key signs everyone out.
inputs = {
  name        = "commerce-intel/product-portfolio/devmoto-operators"
  description = "shop_product_portfolio: operator accounts (bcrypt hashes + roles) and session signing key for tenant devmoto. Populated out-of-band."
}
