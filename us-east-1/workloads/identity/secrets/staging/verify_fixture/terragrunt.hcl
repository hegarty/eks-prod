locals {
  module_path    = "secrets-manager"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Empty shell (shop_docs ADR-0019): the value is written out-of-band by
# shop_keycloak cmd/fixture, never by Terraform, so it is never in state.
# Shape: {"username","subject","rp_id","credential_id","private_key","user_handle","expected_roles"}
# Retained across `eks-lifecycle down` (eks-lifecycle lifecycle.yaml).
inputs = {
  name                    = "keycloak/staging/verify-fixture"
  description             = "Post-deploy fixture passkey (staging only; a virtual-authenticator key, not a person's). Populated out-of-band."
  recovery_window_in_days = 30
  tags = {
    Project     = "identity"
    Environment = "staging"
  }
}
