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

# eks-prod-gitops's "images" workflow, on main only (merged promotions),
# adds a "promoted-<tag>" tag to each pinned image so the ECR lifecycle
# rule 1 keeps it. It re-tags an existing manifest: PutImage with a
# manifest it read back, no layer upload actions, so it cannot introduce
# new image content. Tags are immutable, so it cannot move an existing tag.
inputs = {
  role_name    = "github-eks-prod-gitops-ecr-promote"
  description  = "GitHub Actions (hegarty/eks-prod-gitops, main) tags pinned images promoted-<tag> so the ECR lifecycle policy keeps them"
  provider_arn = dependency.github_oidc.outputs.arn
  subjects     = ["repo:hegarty@1572067/eks-prod-gitops@${local.repo_id}:ref:refs/heads/main"]
  policy_name  = "ecr-tag-promoted-images"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "PinnedRepositories"
        Effect = "Allow"
        Action = ["ecr:DescribeImages", "ecr:BatchGetImage", "ecr:PutImage"]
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
    Purpose = "github-actions-ecr-promote"
  }
}
