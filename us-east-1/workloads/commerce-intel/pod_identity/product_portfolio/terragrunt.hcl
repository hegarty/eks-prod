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
# Lock); invoke one approved model on Bedrock (Nova 2 Lite); and assume one
# management-account role that can only invoke Claude for extraction. No SQS, no other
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
      # Invoice extraction: Amazon Nova 2 Lite through the Bedrock Converse API
      # (app ADR 0009 amendment 2026-12-18), via the US cross-region inference
      # profile (no in-region endpoint in us-east-1). Converse needs
      # InvokeModel on the profile and on the foundation model in every
      # region the profile routes to; the second statement only applies when
      # called through this profile. Keep in step with EXTRACTION_MODEL in
      # eks-prod-gitops.
      {
        Sid      = "InvokeExtractionProfile"
        Effect   = "Allow"
        Action   = ["bedrock:InvokeModel"]
        Resource = ["arn:aws:bedrock:${include.root.locals.aws_region}:${include.root.locals.account_id}:inference-profile/us.amazon.nova-2-lite-v1:0"]
      },
      {
        Sid    = "InvokeExtractionModelViaProfile"
        Effect = "Allow"
        Action = ["bedrock:InvokeModel"]
        Resource = [
          "arn:aws:bedrock:us-east-1::foundation-model/amazon.nova-2-lite-v1:0",
          "arn:aws:bedrock:us-east-2::foundation-model/amazon.nova-2-lite-v1:0",
          "arn:aws:bedrock:us-west-2::foundation-model/amazon.nova-2-lite-v1:0",
        ]
        Condition = {
          StringEquals = {
            "bedrock:InferenceProfileArn" = "arn:aws:bedrock:${include.root.locals.aws_region}:${include.root.locals.account_id}:inference-profile/us.amazon.nova-2-lite-v1:0"
          }
        }
      },
      # Invoice extraction on Claude (app ADR 0009 amendment 2026-12-24): this
      # account is refused Anthropic models, so the worker assumes a role in
      # the management account that can only invoke one Claude model
      # (landingzone management_account/baseline/bedrock-extraction-invoker).
      # The Nova statements above stay so a rollback is configuration only.
      {
        Sid      = "AssumeExtractionBedrockRole"
        Effect   = "Allow"
        Action   = ["sts:AssumeRole", "sts:TagSession"]
        Resource = ["arn:aws:iam::907815944224:role/eks-prod-portfolio-extraction-bedrock"]
      },
    ]
  })
}
