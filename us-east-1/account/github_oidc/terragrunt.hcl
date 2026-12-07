locals {
  module_path    = "github_oidc/provider"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# The account's GitHub Actions OIDC identity provider (shop_docs ADR-0013,
# amended): CI jobs exchange GitHub's token for short-lived AWS credentials,
# so no AWS keys are stored in any repository. Account-wide like
# service_linked_roles: one per AWS account, used by every github_oidc/role
# (e.g. workloads/commerce-intel/github_push/*). It grants nothing on its
# own. The module sets prevent_destroy; eks-lifecycle retains this unit.
#
# APPLIED BY A HUMAN, NOT THE PIPELINE. The eks-lifecycle platform role has
# an explicit deny on identity-plane changes, including
# iam:CreateOpenIDConnectProvider (hegarty/terraform eks_lifecycle/pipelines,
# NoIdentityPlaneChanges) - deliberately: automation must not be able to
# create new ways into the account. Apply it once with your own SSO admin
# credentials:
#   cd us-east-1/account/github_oidc && terragrunt apply
# After that the pipeline only plans it ("No changes") and `down` retains it.
# Any later change to the provider is a laptop apply as well.
#
# Belongs in landingzone's member_accounts/<acct>/baseline/ once eks-prod is
# onboarded there - move it with a state move, not destroy/create (a new
# provider ARN would break every role's trust policy).
inputs = {
  tags = {
    Purpose = "github-actions-oidc"
  }
}
