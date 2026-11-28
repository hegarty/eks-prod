locals {
  module_path    = "eks/pod_identity"
  module_version = "v1.0.0"
  log_group      = "/aws/eks/eks-prod/events"
}

dependency "cluster" {
  config_path = "../../../cluster"
}

dependency "log_groups" {
  config_path = "../../cloudwatch_log_groups"
}

include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

terraform {
  source = format(include.root.locals.module_source, "${local.module_path}?ref=${local.module_path}/${local.module_version}")
}

# IAM for the otel-collector Deployment (addons/otel_collector), which
# watches Kubernetes Events and ships them to CloudWatch. Write-only, and
# only to the events log group.
inputs = {
  cluster_name         = dependency.cluster.outputs.cluster_name
  namespace            = "observability"
  service_account_name = "otel-collector"
  role_name            = "eks-prod-otel-collector"
  policy_name          = "eks-prod-otel-collector-policy"
  policy_description   = "otel-collector: write Kubernetes Events to ${local.log_group}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "WriteKubernetesEvents"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams",
        ]
        Resource = [
          dependency.log_groups.outputs.arns[local.log_group],
          "${dependency.log_groups.outputs.arns[local.log_group]}:*",
        ]
      },
    ]
  })
}
