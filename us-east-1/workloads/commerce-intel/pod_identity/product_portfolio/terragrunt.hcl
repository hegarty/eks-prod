locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../../eks/cluster"
}

dependency "rds" {
  config_path = "../../rds"
}

dependency "shopify_secret" {
  config_path = "../../secrets/shopify_devmoto_portfolio"
}

dependency "operators_secret" {
  config_path = "../../secrets/product_portfolio_operators"
}

# OIDC sign-in through production Keycloak (shop_docs ADR-0019; app ADR 0008):
# the devmoto-app client secret. The session key comes from the operators
# secret's existing session_key field.
dependency "oidc_client_secret" {
  config_path = "../../../identity/secrets/prod/client_devmoto_app"
}

# Financial documents (app ADR 0009; shop_docs ADR-0020): the Object Lock
# bucket the web pod uploads to and the extract worker reads from.
dependency "documents_bucket" {
  config_path = "../../s3/financial_documents"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# One role for the web pod, the sync CronJob and the extract worker (same
# ServiceAccount). It can read exactly four secrets; put and get objects in
# the financial documents bucket (no delete, no list, no bypassing Object
# Lock); and invoke one approved Claude model on Bedrock. No SQS, no other
# bucket, no other tenant's secrets. The Shopify app behind shopify_secret is
# read-only.
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "commerce-intel"
  service_account_name = "shop-product-portfolio"
  role_name            = "eks-prod-shop-product-portfolio"
  policy_name          = "eks-prod-shop-product-portfolio-policy"
  policy_description   = "DB + read-only Shopify app + operator/session + OIDC client secrets, financial documents bucket, Bedrock extraction model for shop_product_portfolio"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadPortfolioSecrets"
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          dependency.rds.outputs.secret_arn,
          dependency.shopify_secret.outputs.secret_arn,
          dependency.operators_secret.outputs.secret_arn,
          dependency.oidc_client_secret.outputs.secret_arn,
        ]
      },
      # Content-addressed, write-once objects. The app sends If-None-Match: *
      # and a SHA-256 checksum; Object Lock applies the bucket's default
      # retention, so no object-lock or retention actions are granted.
      {
        Sid      = "PutGetFinancialDocuments"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = ["${dependency.documents_bucket.outputs.bucket_arn}/*"]
      },
      # Claude on Amazon Bedrock through the bedrock-mantle (Messages API)
      # endpoint. CreateInference is authorised on the project resource and
      # scoped to models with the bedrock-mantle:Model condition key
      # (Service Authorization Reference, bedrock-mantle). Keep the model in
      # step with EXTRACTION_MODEL in eks-prod-gitops.
      {
        Sid      = "InvokeExtractionModel"
        Effect   = "Allow"
        Action   = ["bedrock-mantle:CreateInference"]
        Resource = ["arn:aws:bedrock-mantle:${include.root.locals.aws_region}:${include.root.locals.account_id}:project/*"]
        Condition = {
          StringEquals = {
            "bedrock-mantle:Model" = ["anthropic.claude-opus-5-5"]
          }
        }
      },
    ]
  })
}
