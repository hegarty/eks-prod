locals {
  module_path    = "acm/dns_certificate"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Public certificate for the DevMoto edge (../edge). devmoto.us is hosted in
# the ORGANIZATION MANAGEMENT account (907815944224, zone
# Z01087331AJV5PD2TAFOC, maintained by hand) and nothing in this account
# writes to it. After applying this unit, add each entry of the
# validation_records output to that zone as a CNAME and leave it there (ACM
# renews against it). Then apply ../edge. See shop_keycloak
# docs/operations.md section 1.
#
# RETAINED: deleting it would mean re-adding validation records.
inputs = {
  hostnames = [
    "auth.devmoto.us",
    "app.devmoto.us",
    "auth.staging.devmoto.us",
    "app.staging.devmoto.us",
  ]
  tags = {
    Project = "identity"
  }
}
