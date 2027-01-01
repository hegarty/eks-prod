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

# Empty shell for shop_advertising's sign-in session key: JSON
# {"session_key": "<base64 of 32+ random bytes>"}. It seals the OIDC sign-in
# flow cookie of the /ads app (shop_docs ADR-0022 amendment 1, D1). Set
# out-of-band and never through Terraform; only pod_identity/advertising may
# read it. Rotating it signs everyone out of /ads, nothing else.
#
# Create it by hand once, then adopt it:
#   aws secretsmanager create-secret --name commerce-intel/shop-advertising/session \
#     --secret-string "{\"session_key\":\"$(openssl rand -base64 48)\"}"
#   terragrunt import aws_secretsmanager_secret.this commerce-intel/shop-advertising/session
inputs = {
  name        = "commerce-intel/shop-advertising/session"
  description = "shop_advertising: /ads sign-in session key (base64, 32+ bytes). Populated out-of-band."
}
