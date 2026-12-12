locals {
  module_path    = "github_oidc/role"
  module_version = "v1.1.0"

  # hegarty/shop_keycloak's numeric repo ID (`gh api repos/hegarty/shop_keycloak
  # --jq .id`). GitHub sends the immutable subject form for this repo
  # (actions/oidc/customization/sub: use_immutable_subject true), so the name
  # alone never matches.
  repo_id = "1494256301"
}

dependency "github_oidc" {
  config_path = "../../../../account/github_oidc"
}

dependency "ecr_keycloak" {
  config_path = "../../ecr/keycloak"
}

dependency "ecr_reconciler" {
  config_path = "../../ecr/keycloak_reconciler"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# shop_keycloak's release job (main branch only) pushes the Keycloak and
# reconciler images. It cannot deploy: promotion is a human PR to
# eks-prod-gitops (shop_docs ADR-0013).
inputs = {
  role_name    = "github-shop-keycloak-ecr-push"
  description  = "GitHub Actions (hegarty/shop_keycloak, main) pushes images to ECR identity/keycloak and identity/keycloak-reconciler"
  provider_arn = dependency.github_oidc.outputs.arn
  subjects     = ["repo:hegarty@1572067/shop_keycloak@${local.repo_id}:ref:refs/heads/main"]
  policy_name  = "ecr-push-shop-keycloak"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "PushOwnRepositories"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage",
          "ecr:BatchGetImage",
          "ecr:DescribeImages",
        ]
        Resource = [dependency.ecr_keycloak.outputs.all.arn, dependency.ecr_reconciler.outputs.all.arn]
      },
    ]
  })

  tags = {
    Purpose = "github-actions-ecr-push"
  }
}
