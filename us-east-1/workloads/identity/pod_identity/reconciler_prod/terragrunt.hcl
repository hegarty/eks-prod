locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

dependency "reconciler" {
  config_path = "../../secrets/prod/reconciler"
}

dependency "client_devmoto_app" {
  config_path = "../../secrets/prod/client_devmoto_app"
}

dependency "smtp" {
  config_path = "../../secrets/prod/smtp"
}

dependency "bootstrap_admin" {
  config_path = "../../secrets/prod/bootstrap_admin"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Realm reconciler (prod): its own client secret, the devmoto-app client secret it sets, SMTP, and the bootstrap admin (first run only).
# GetSecretValue on exactly these secrets; nothing else (no other
# environment's secrets, no RDS master credentials, no S3/SQS).
# Re-created on every `up` (the association is cluster-scoped).
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "keycloak"
  service_account_name = "keycloak-reconciler"
  role_name            = "eks-prod-keycloak-reconciler-prod"
  policy_name          = "eks-prod-keycloak-reconciler-prod-policy"
  policy_description   = "Realm reconciler (prod): its own client secret, the devmoto-app client secret it sets, SMTP, and the bootstrap admin (first run only)"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadOwnSecrets"
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          dependency.reconciler.outputs.secret_arn,
          dependency.client_devmoto_app.outputs.secret_arn,
          dependency.smtp.outputs.secret_arn,
          dependency.bootstrap_admin.outputs.secret_arn,
        ]
      },
    ]
  })
}
