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

# Empty shell for the JSON key of Google Ads service account devmoto-ads-mvp
# (Google Cloud project devmoto-ads, Standard access in Google Ads), set
# out-of-band and never through Terraform - shop_docs ADR-0022. Only
# shop_advertising's Pod Identity role (pod_identity/advertising) may read
# it. Target before M6: Workload Identity Federation from that role, then
# this key is deleted.
#
# The secret was created by hand, with its value, on 2026-12-30; adopt it
# once with:
#   terragrunt import aws_secretsmanager_secret.this commerce-intel/google-ads/devmoto
inputs = {
  name        = "commerce-intel/google-ads/devmoto"
  description = "shop_advertising: Google Ads service account devmoto-ads-mvp JSON key (Standard access) for tenant devmoto. Populated out-of-band."
}
