locals {
  module_path    = "ecr"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

inputs = {
  name                 = "commerce-intel/shop-advertising"
  image_tag_mutability = "IMMUTABLE"
  scan_on_push         = true

  # Rule 1 keeps every image an environment has been promoted to:
  # eks-prod-gitops tags each pinned digest "promoted-<tag>" when it lands on
  # main (workflow "images"), and ECR never lets a lower-priority rule expire
  # an image matching a higher-priority rule. Same policy as
  # shop-product-portfolio, whose pinned image rule 2 alone once expired.
  lifecycle_policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep promoted images (tagged by eks-prod-gitops)"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["promoted-"]
          countType     = "imageCountMoreThan"
          countNumber   = 200
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep last 10 tagged images"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["v"]
          countType     = "imageCountMoreThan"
          countNumber   = 10
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 3
        description  = "Expire untagged images after 7 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = { type = "expire" }
      },
    ]
  })
}
