locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

dependency "reconciler" {
  config_path = "../../secrets/staging/reconciler"
}

dependency "client_devmoto_app" {
  config_path = "../../secrets/staging/client_devmoto_app"
}

dependency "client_devmoto_verify" {
  config_path = "../../secrets/staging/client_devmoto_verify"
}

dependency "smtp" {
  config_path = "../../secrets/staging/smtp"
}

dependency "bootstrap_admin" {
  config_path = "../../secrets/staging/bootstrap_admin"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Realm reconciler (staging), incl. the verification client secret.
# GetSecretValue on exactly these secrets; nothing else (no other
# environment's secrets, no RDS master credentials, no S3/SQS).
# Re-created on every `up` (the association is cluster-scoped).
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "keycloak-staging"
  service_account_name = "keycloak-reconciler"
  role_name            = "eks-prod-keycloak-reconciler-staging"
  policy_name          = "eks-prod-keycloak-reconciler-staging-policy"
  policy_description   = "Realm reconciler (staging), incl. the verification client secret"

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
          dependency.client_devmoto_verify.outputs.secret_arn,
          dependency.smtp.outputs.secret_arn,
          dependency.bootstrap_admin.outputs.secret_arn,
        ]
      },
    ]
  })
}
