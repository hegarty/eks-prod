locals {
  module_path    = "ses/domain_identity"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Invitation and recovery email for Keycloak (execute-actions email), sent
# from no-reply@auth.devmoto.us. The dns_records output (3 DKIM CNAMEs, plus
# MX + SPF TXT on mail.auth.devmoto.us) is added BY HAND to the devmoto.us
# zone (management account). None touch the apex or its Google Workspace MX.
# One sender user per environment; access keys and the derived SMTP password
# are created by scripts/keycloak/ses-smtp-credentials.sh straight into
# Secrets Manager (keycloak/<env>/smtp), never into state.
# SES in this account is in the sandbox (checked 2026-12-08: production
# access false, 200/day): request production access (manual) before
# inviting anyone whose address isn't verified.
inputs = {
  domain              = "auth.devmoto.us"
  mail_from_subdomain = "mail"
  senders = {
    "ses-smtp-keycloak-prod"    = "no-reply@auth.devmoto.us"
    "ses-smtp-keycloak-staging" = "no-reply@auth.devmoto.us"
  }
  tags = {
    Project = "identity"
  }
}
