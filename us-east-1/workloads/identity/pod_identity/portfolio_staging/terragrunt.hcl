locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

dependency "app_db" {
  config_path = "../../secrets/staging/app_db"
}

dependency "app_session" {
  config_path = "../../secrets/staging/app_session"
}

dependency "client_devmoto_app" {
  config_path = "../../secrets/staging/client_devmoto_app"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# STAGING shop_product_portfolio: its own database, session key and the staging devmoto-app client secret.
# GetSecretValue on exactly these secrets; nothing else (no other
# environment's secrets, no RDS master credentials, no S3/SQS).
# Re-created on every `up` (the association is cluster-scoped).
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "devmoto-staging"
  service_account_name = "shop-product-portfolio"
  role_name            = "eks-prod-devmoto-staging-portfolio"
  policy_name          = "eks-prod-devmoto-staging-portfolio-policy"
  policy_description   = "STAGING shop_product_portfolio: its own database, session key and the staging devmoto-app client secret"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadOwnSecrets"
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          dependency.app_db.outputs.secret_arn,
          dependency.app_session.outputs.secret_arn,
          dependency.client_devmoto_app.outputs.secret_arn,
        ]
      },
    ]
  })
}
