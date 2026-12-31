locals {
  module_path    = "github_oidc/role"
  module_version = "v1.1.0"
}

dependency "github_oidc" {
  config_path = "../../../../account/github_oidc"
}

dependency "ecr" {
  config_path = "../../ecr/shop-advertising"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# The role shop_advertising's CI release job assumes (GitHub OIDC, no stored
# keys) to push release images - shop_docs ADR-0013, ADR-0022. Trust: only
# workflows on that repo's main branch (merged, reviewed code). Until the
# repo's rulesets exist (blocked on GitHub Pro), any push to main can use it.
# Permissions: push to its own ECR repository, nothing else. Pulling to the
# cluster uses the node role, and promotion is a human PR to eks-prod-gitops;
# this role can't deploy.
inputs = {
  role_name    = "github-shop-advertising-ecr-push"
  description  = "GitHub Actions (hegarty/shop_advertising, main) pushes images to ECR commerce-intel/shop-advertising"
  provider_arn = dependency.github_oidc.outputs.arn
  # GitHub's immutable subject format: owner and repo pinned by numeric ID
  # (hegarty = 1572067, shop_advertising = 1518742648), so a renamed or
  # re-created repo can't match (the name-only form is never sent).
  subjects    = ["repo:hegarty@1572067/shop_advertising@1518742648:ref:refs/heads/main"]
  policy_name = "ecr-push-shop-advertising"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Account-level by AWS design: the registry login token can't be
        # scoped to a repository. It grants nothing without the next block.
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "PushOwnRepository"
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
        Resource = dependency.ecr.outputs.all.arn
      },
    ]
  })

  tags = {
    Purpose = "github-actions-ecr-push"
  }
}
