locals {
  module_path    = "route53/alias_records"
  module_version = "v1.0.0"

  # The devmoto.us zone lives in the MANAGEMENT account. This unit can change
  # only the four DevMoto hostnames there, as A/AAAA records, through a role
  # created by landingzone (management_account/baseline/
  # route53-devmoto-edge-records). Every other record in the zone stays
  # hand-managed and out of reach.
  zone_id     = "Z01087331AJV5PD2TAFOC" # devmoto.us
  dns_account = "907815944224"
  dns_role    = "arn:aws:iam::907815944224:role/eks-prod-devmoto-edge-records"
}

dependency "edge" {
  config_path = "../edge"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

# A Terraform override file (*_override.tf) merges into root.hcl's provider
# block: these arguments replace its allowed_account_ids and add assume_role,
# so the records are written in the management account through the scoped
# role. Terraform state stays in eks-prod's own bucket (remote_state is
# unchanged).
generate "provider_dns_account" {
  path      = "provider_override.tf"
  if_exists = "overwrite_terragrunt"
  contents  = <<PROVIDER
provider "aws" {
  region = "${include.root.locals.aws_region}"

  assume_role {
    role_arn     = "${local.dns_role}"
    session_name = "eks-prod-identity-dns"
  }

  # Only the management account's zone may be operated on by this unit.
  allowed_account_ids = ["${local.dns_account}"]
}
PROVIDER
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# EPHEMERAL, like ../edge: `eks-lifecycle up` creates the ALB and then these
# alias A records; `down` deletes the records and then the ALB. So
# auth./app.devmoto.us (and staging) always point at whichever ALB exists,
# and nothing is paid for while the cluster is down.
inputs = {
  zone_id = local.zone_id
  records = [
    for r in dependency.edge.outputs.dns_records : {
      name           = r.name
      alias_dns_name = r.value
      alias_zone_id  = r.alias_zone_id
    }
  ]
}
