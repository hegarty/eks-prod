locals {
  module_path    = "github_oidc/role"
  module_version = "v1.1.0"

  # hegarty/eks-prod-gitops's numeric repo ID (`gh api repos/hegarty/eks-prod-gitops
  # --jq .id`). GitHub sends the immutable subject form for this repo
  # (use_immutable_subject true), so the name alone never matches.
  repo_id = "1478442874"
}

dependency "github_oidc" {
  config_path = "../../../../account/github_oidc"
}

dependency "ecr_portfolio" {
  config_path = "../../../commerce-intel/ecr/shop-product-portfolio"
}

dependency "ecr_ingestor" {
  config_path = "../../../commerce-intel/ecr/shop-ingestor"
}

dependency "ecr_keycloak" {
  config_path = "../../../identity/ecr/keycloak"
}

dependency "ecr_reconciler" {
  config_path = "../../../identity/ecr/keycloak_reconciler"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# eks-prod-gitops's "images" workflow, on every pull request and on main,
# checks that each image digest the repo pins still exists in ECR (an
# expired pin stalled lifecycle up on 2026-12-28). Read-only: it can only
# describe images in the repositories the repo pins. Fork pull requests get
# no OIDC token, so only branches of this repo can use it.
inputs = {
  role_name    = "github-eks-prod-gitops-ecr-check"
  description  = "GitHub Actions (hegarty/eks-prod-gitops, pull requests and main) checks that pinned image digests exist in ECR"
  provider_arn = dependency.github_oidc.outputs.arn
  subjects     = ["repo:hegarty@1572067/eks-prod-gitops@${local.repo_id}:pull_request", "repo:hegarty@1572067/eks-prod-gitops@${local.repo_id}:ref:refs/heads/main"]
  policy_name  = "ecr-check-pinned-images"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "PinnedRepositories"
        Effect = "Allow"
        Action = ["ecr:DescribeImages"]
        Resource = [
          dependency.ecr_portfolio.outputs.all.arn,
          dependency.ecr_ingestor.outputs.all.arn,
          dependency.ecr_keycloak.outputs.all.arn,
          dependency.ecr_reconciler.outputs.all.arn,
        ]
      },
    ]
  })

  tags = {
    Purpose = "github-actions-ecr-check"
  }
}
