locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

# The Google Ads service account key (shop_docs ADR-0022). This role is its
# only reader. The advertising schema's DB credentials are added here when
# the service first stores data (M2).
dependency "google_ads_secret" {
  config_path = "../../secrets/google_ads_devmoto"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Retained across eks-lifecycle down (owner decision 2026-12-30): the role
# and policy survive; the Pod Identity association is deleted with the
# cluster and recreated on the next up.
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "commerce-intel"
  service_account_name = "shop-advertising"
  role_name            = "eks-prod-shop-advertising"
  policy_name          = "eks-prod-shop-advertising-policy"
  policy_description   = "Google Ads service account key read for shop_advertising"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadGoogleAdsKey"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [dependency.google_ads_secret.outputs.secret_arn]
      },
    ]
  })
}
