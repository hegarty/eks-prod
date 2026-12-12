locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
}

dependency "cluster" {
  config_path = "../../../cluster"
}

dependency "edge" {
  config_path = "../../../../workloads/identity/edge"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# AWS Load Balancer Controller, used ONLY for TargetGroupBinding: it keeps
# the persistent, Terraform-owned target groups (workloads/identity/edge)
# registered with the current nodes. It deliberately cannot create, modify
# or delete load balancers, listeners, rules, target groups or security
# groups - so no Ingress/Service in the shared cluster can open a new public
# entry point through it (shop_docs ADR-0019). Register/deregister is
# limited to the edge's own target groups.
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "kube-system"
  service_account_name = "aws-load-balancer-controller"
  role_name            = "eks-prod-aws-load-balancer-controller"
  policy_name          = "eks-prod-aws-load-balancer-controller-tgb-only"
  policy_description   = "TargetGroupBinding only: describe + register/deregister targets on the identity edge target groups"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Describe"
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:DescribeLoadBalancers",
          "elasticloadbalancing:DescribeListeners",
          "elasticloadbalancing:DescribeTargetGroups",
          "elasticloadbalancing:DescribeTargetGroupAttributes",
          "elasticloadbalancing:DescribeTargetHealth",
          "elasticloadbalancing:DescribeTags",
          "ec2:DescribeInstances",
          "ec2:DescribeNetworkInterfaces",
          "ec2:DescribeSecurityGroups",
          "ec2:DescribeSubnets",
          "ec2:DescribeVpcs",
          "ec2:DescribeAvailabilityZones",
        ]
        Resource = "*"
      },
      {
        Sid      = "RegisterOnEdgeTargetGroupsOnly"
        Effect   = "Allow"
        Action   = ["elasticloadbalancing:RegisterTargets", "elasticloadbalancing:DeregisterTargets"]
        Resource = [for tg in values(dependency.edge.outputs.target_groups) : tg.arn]
      },
    ]
  })
}
