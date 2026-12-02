# aws_region and aws_partition resolve from the provider configuration without an
# API call, so offline plans (examples/ci) still work.
data "aws_region" "current" {}

data "aws_partition" "current" {}

# Read only when the CloudWatch delivery role is created, so S3-only configurations
# (including the offline examples/ci plan) make no STS call.
data "aws_caller_identity" "current" {
  count = var.flow_logs_cloudwatch_enabled ? 1 : 0
}
