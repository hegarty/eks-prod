locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

dependency "rds" {
  config_path = "../../rds"
}

dependency "shopify_secret" {
  config_path = "../../secrets/shopify_devmoto_portfolio"
}

dependency "operators_secret" {
  config_path = "../../secrets/product_portfolio_operators"
}

# OIDC sign-in through production Keycloak (shop_docs ADR-0019; app ADR 0008):
# the devmoto-app client secret. The session key comes from the operators
# secret's existing session_key field.
dependency "oidc_client_secret" {
  config_path = "../../../identity/secrets/prod/client_devmoto_app"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# One role for the web pod and the sync CronJob (same ServiceAccount). It can
# read exactly four secrets and nothing else: no S3, no SQS, no other
# tenant's secrets. The Shopify app behind shopify_secret is read-only.
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "commerce-intel"
  service_account_name = "shop-product-portfolio"
  role_name            = "eks-prod-shop-product-portfolio"
  policy_name          = "eks-prod-shop-product-portfolio-policy"
  policy_description   = "DB + read-only Shopify app + operator/session + OIDC client secrets for shop_product_portfolio"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadPortfolioSecrets"
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          dependency.rds.outputs.secret_arn,
          dependency.shopify_secret.outputs.secret_arn,
          dependency.operators_secret.outputs.secret_arn,
          dependency.oidc_client_secret.outputs.secret_arn,
        ]
      },
    ]
  })
}
