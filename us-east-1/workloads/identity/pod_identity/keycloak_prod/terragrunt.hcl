locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

dependency "db" {
  config_path = "../../secrets/prod/db"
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

# Keycloak server (prod): its database credentials and the temporary bootstrap admin.
# GetSecretValue on exactly these secrets; nothing else (no other
# environment's secrets, no RDS master credentials, no S3/SQS).
# Re-created on every `up` (the association is cluster-scoped).
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "keycloak"
  service_account_name = "keycloak"
  role_name            = "eks-prod-keycloak-prod"
  policy_name          = "eks-prod-keycloak-prod-policy"
  policy_description   = "Keycloak server (prod): its database credentials and the temporary bootstrap admin"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadOwnSecrets"
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          dependency.db.outputs.secret_arn,
          dependency.bootstrap_admin.outputs.secret_arn,
        ]
      },
    ]
  })
}
