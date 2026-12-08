locals {
  module_path    = "github_oidc/role"
  module_version = "v1.1.0"
}

dependency "github_oidc" {
  config_path = "../../../../account/github_oidc"
}

dependency "ecr" {
  config_path = "../../ecr/shop-product-portfolio"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# The role shop_product_portfolio's CI assumes (GitHub OIDC, no stored keys)
# to push release images - shop_docs ADR-0013. Trust: only workflows on that
# repo's main branch (merged, reviewed code). Permissions: push to its own
# ECR repository, nothing else. Pulling to the cluster uses the node role,
# and promotion is a human PR to eks-prod-gitops; this role can't deploy.
inputs = {
  role_name    = "github-shop-product-portfolio-ecr-push"
  description  = "GitHub Actions (hegarty/shop_product_portfolio, main) pushes images to ECR commerce-intel/shop-product-portfolio"
  provider_arn = dependency.github_oidc.outputs.arn
  # GitHub's immutable subject format (the repo reports
  # use_immutable_subject: true): owner and repo pinned by numeric ID
  # (hegarty = 1572067, shop_product_portfolio = 1485946124), so a renamed or
  # re-created repo can't match. The name-only form was never sent, and
  # the first release run was refused (2026-12-08).
  subjects    = ["repo:hegarty@1572067/shop_product_portfolio@1485946124:ref:refs/heads/main"]
  policy_name = "ecr-push-shop-product-portfolio"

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
