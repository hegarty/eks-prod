locals {
  module_path    = "baseline/service_linked_roles"
  module_version = "v1.0.0"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# Account-wide, not cluster-scoped: us-east-1/account/ holds resources that
# exist once per AWS account (IAM is global; "us-east-1" here is only where
# the state lives). Nothing under us-east-1/eks depends on this unit and it
# depends on nothing, so it can be applied independently.
#
# Belongs in landingzone's member_accounts/<acct>/baseline/ once eks-prod is
# onboarded there - move it with a state move, not destroy/create (deleting
# the spot role fails while spot instances are running anyway).
inputs = {
  aws_service_names = [
    # EC2 Spot. Karpenter's CreateFleet calls for spot capacity need this to
    # already exist - without it every spot launch fails with
    # AuthFailure.ServiceLinkedRoleCreationNotPermitted (Karpenter's role
    # can't create it lazily), and the NodePool silently falls back to
    # on-demand. Found 2026-11-28 via the Karpenter Grafana dashboard.
    "spot.amazonaws.com",
  ]
}
