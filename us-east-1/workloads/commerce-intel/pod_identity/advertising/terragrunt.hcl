locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

# The Google Ads service account key (shop_docs ADR-0022). This role is its
# only reader.
dependency "google_ads_secret" {
  config_path = "../../secrets/google_ads_devmoto"
}

# The platform database (schema advertising, and Product Portfolio's tables
# read-only; ADR-0022 amendment 1, decision 4): the RDS module's secret, the
# same one shop_ingestor and Product Portfolio read.
dependency "rds" {
  config_path = "../../rds"
}

# /ads sign-in through production Keycloak (amendment 1, D1): the devmoto-app
# client secret (shared with Product Portfolio: one client for app.devmoto.us)
# and this app's own secret (session key, Google Ads customer ID).
dependency "oidc_client_secret" {
  config_path = "../../../identity/secrets/prod/client_devmoto_app"
}

dependency "session_secret" {
  config_path = "../../secrets/advertising_devmoto"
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
  policy_description   = "Google Ads key, DB, devmoto-app OIDC client and shop_advertising settings secrets"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadAdvertisingSecrets"
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          dependency.google_ads_secret.outputs.secret_arn,
          dependency.rds.outputs.secret_arn,
          dependency.oidc_client_secret.outputs.secret_arn,
          dependency.session_secret.outputs.secret_arn,
        ]
      },
    ]
  })
}
