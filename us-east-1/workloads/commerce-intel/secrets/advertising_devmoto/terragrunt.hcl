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

# Empty shell for shop_advertising's own settings for tenant devmoto, JSON:
#   {"session_key": "<base64 of 32+ random bytes>",
#    "google_ads_customer_id": "<ten digits>"}
# session_key seals the /ads sign-in flow cookie (shop_docs ADR-0022
# amendment 1, D1); rotating it signs everyone out of /ads, nothing else. The
# customer ID lives here rather than in eks-prod-gitops because that
# repository is public. Set out-of-band and never through Terraform; only
# pod_identity/advertising may read it.
#
# Create it by hand once, then adopt it:
#   aws secretsmanager create-secret --name commerce-intel/shop-advertising/devmoto \
#     --secret-string "{\"session_key\":\"$(openssl rand -base64 48)\",\"google_ads_customer_id\":\"<ten digits>\"}"
#   terragrunt import aws_secretsmanager_secret.this commerce-intel/shop-advertising/devmoto
inputs = {
  name        = "commerce-intel/shop-advertising/devmoto"
  description = "shop_advertising settings for tenant devmoto: /ads session key and Google Ads customer ID. Populated out-of-band."
}
