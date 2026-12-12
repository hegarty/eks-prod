locals {
  module_path    = "edge/public_alb"
  module_version = "v1.0.0"
}

dependency "vpc" {
  config_path = "../../../networking/vpc"
}

dependency "certificate" {
  config_path = "../certificate"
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
# PERSISTENT - retained by `eks-lifecycle down` - so the issuer URL, the
# WebAuthn RP ID hostnames and the app callback never change when the
# runtime is rebuilt or moved to ECS Fargate. In-cluster workloads attach by
# target group NAME (TargetGroupBinding in eks-prod-gitops).
#
# Keycloak hosts forward ONLY the DevMoto realm and static resources. Admin
# console/API (/admin), the master realm, /metrics, /health and the
# management port are never routed: they get the ALB's fixed 404. On these
# hosts a WAF rule also 404s any path with %, ;, \ or /.. (Keycloak decodes
# and normalises paths, so /realms/devmoto/%2e%2e/master would otherwise
# reach the master realm through the allow-listed prefix).
#
# DNS is added BY HAND in the devmoto.us zone (management account): apply
# fails at the certificate wait until ../certificate's validation CNAMEs are
# in place. Afterwards the dns_records output gives the four hostname records
# (CNAME to the ALB DNS name). See operations.md section 1.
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

  deny_body           = "Not Found"
  deletion_protection = true

  tags = {
    Project = "identity"
  }
}
