locals {
  module_path    = "github_oidc/role"
  module_version = "v1.1.0"
  repo_id        = "1494256301" # see ../../github_push/shop_keycloak
}

dependency "github_oidc" {
  config_path = "../../../../account/github_oidc"
}

dependency "fixture" {
  config_path = "../../secrets/staging/verify_fixture"
}

dependency "verify_client" {
  config_path = "../../secrets/staging/client_devmoto_verify"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# The post-deploy suite in CI (shop_keycloak .github/workflows/
# postdeploy-staging.yml, GitHub environment "staging"): read the STAGING
# fixture passkey and the STAGING verification client secret. Nothing in
# production, no write access, no cluster access - the suite only talks to
# the public staging endpoints.
inputs = {
  role_name    = "github-shop-keycloak-verify-staging"
  description  = "GitHub Actions (hegarty/shop_keycloak, environment staging) reads the staging post-deploy fixture"
  provider_arn = dependency.github_oidc.outputs.arn
  subjects     = ["repo:hegarty@1572067/shop_keycloak@${local.repo_id}:environment:staging"]
  policy_name  = "read-staging-verify-fixture"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "ReadStagingFixture"
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [dependency.fixture.outputs.secret_arn, dependency.verify_client.outputs.secret_arn]
    }]
  })

  tags = {
    Purpose = "github-actions-postdeploy-staging"
  }
}
