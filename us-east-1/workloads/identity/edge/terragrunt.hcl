locals {
  module_path    = "edge/public_alb"
  module_version = "v1.1.1"
}

dependency "vpc" {
  config_path = "../../../networking/vpc"
}

dependency "certificate" {
  config_path = "../certificate"
}

# Its gateways' current public IPs join the allow-list (below), so in-cluster
# callers - the app reaching its OIDC issuer - get through. The NAT is
# disposable and gets a new address each `up`; this keeps up with it.
dependency "nat" {
  config_path = "../../../networking/nat"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# The public edge for DevMoto identity and the DevMoto app (shop_docs
# ADR-0019): one internet-facing ALB using the ../certificate certificate.
# EPHEMERAL: `eks-lifecycle up` creates it (and ../dns points the hostnames
# at it); `down` destroys it, so nothing is paid for while the cluster is
# down. The hostnames - issuer URL, WebAuthn RP ID, app callback - never
# change; only the ALB behind them does. The certificate (../certificate)
# stays retained. In-cluster workloads attach by target group NAME
# (TargetGroupBinding in eks-prod-gitops), so a new ALB needs no GitOps change.
#
# Keycloak hosts forward ONLY the DevMoto realm and static resources. Admin
# console/API (/admin), the master realm, /metrics, /health and the
# management port are never routed: they get the ALB's fixed 404. On these
# hosts a WAF rule also 404s any path with %, ;, \ or /.. (Keycloak decodes
# and normalises paths, so /realms/devmoto/%2e%2e/master would otherwise
# reach the master realm through the allow-listed prefix).
#
# SOURCE ALLOW-LIST: the WAF 403s every source not in SSM parameter
# /eks-prod/edge/allowed-sources (the owner's address; never in Git) or the
# NAT gateways' current IPs. Change it with scripts/edge/allowed-sources.sh,
# which also updates the live IP set. Missing parameter -> this unit fails
# to plan (closed, not open). Remove the input to open the edge again.
#
# DNS: ../dns writes the four hostname records (alias A) in the
# management account's devmoto.us zone through a role limited to exactly
# those names. ../certificate's validation CNAMEs stay hand-added there.
inputs = {
  name              = "devmoto-edge"
  vpc_id            = dependency.vpc.outputs.vpc_id
  vpc_cidr          = dependency.vpc.outputs.vpc_cidr
  public_subnet_ids = values(dependency.vpc.outputs.public_subnets)
  certificate_arn   = dependency.certificate.outputs.certificate_arn

  routes = {
    "kc-prod" = {
      hostname          = "auth.devmoto.us"
      path_patterns     = ["/realms/devmoto/*", "/resources/*"]
      health_check_path = "/realms/devmoto/.well-known/openid-configuration"
      priority          = 100
      strict_paths      = true
    }
    # shop_advertising's /ads app (shop_docs ADR-0022 amendment 1, D1): same
    # host, same allow-list, evaluated before app-prod's catch-all. Attached by
    # the ads-prod TargetGroupBinding in eks-prod-gitops.
    "ads-prod" = {
      hostname          = "app.devmoto.us"
      path_patterns     = ["/ads", "/ads/*"]
      health_check_path = "/healthz"
      priority          = 105
    }
    "app-prod" = {
      hostname          = "app.devmoto.us"
      path_patterns     = ["/*"]
      health_check_path = "/healthz"
      priority          = 110
    }
    "kc-staging" = {
      hostname          = "auth.staging.devmoto.us"
      path_patterns     = ["/realms/devmoto/*", "/resources/*"]
      health_check_path = "/realms/devmoto/.well-known/openid-configuration"
      priority          = 200
      strict_paths      = true
    }
    "app-staging" = {
      hostname          = "app.staging.devmoto.us"
      path_patterns     = ["/*"]
      health_check_path = "/healthz"
      priority          = 210
    }
  }

  allowed_source_parameter = "/eks-prod/edge/allowed-sources"
  allowed_nat_gateway_ids  = values(dependency.nat.outputs.ids)

  deny_body = "Not Found"
  # Off: eks-lifecycle down deletes the ALB with the cluster.
  deletion_protection = false

  tags = {
    Project = "identity"
  }
}
