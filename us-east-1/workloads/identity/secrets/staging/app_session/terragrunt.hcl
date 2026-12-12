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
# scripts/keycloak/populate-secrets.sh session-key, never by Terraform, so it is never in state.
# Shape: {"session_key"}
# Retained across `eks-lifecycle down` (eks-lifecycle lifecycle.yaml).
inputs = {
  name                    = "devmoto/staging/app-session"
  description             = "Staging app session/auth-flow cookie key (base64, >= 32 random bytes). Populated out-of-band."
  recovery_window_in_days = 30
  tags = {
    Project     = "identity"
    Environment = "staging"
  }
}
