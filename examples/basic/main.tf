# Devotica terraform-aws-inspection-vpc — Basic Example
# All security-sensitive settings are enforced by the module and cannot be changed.
# Review each variable description before changing values for your environment.
#
# This example shows the minimum required inputs.
# Every ID and ARN below is illustrative — replace with your real values.
# In a real stack, firewall_endpoint_ids_by_az comes from the Network Firewall module
# deployed into this module's firewall subnets (see the README "Deployment guide").

provider "aws" {
  region = "ap-south-1"
}

module "inspection_vpc" {
  source = "../.."

  name               = "inspection-mumbai"
  vpc_cidr           = "100.64.0.0/23"
  availability_zones = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

  # From terraform-aws-transit-gateway outputs
  transit_gateway_id             = "tgw-0a1b2c3d4e5f60718"
  transit_gateway_route_table_id = "tgw-rtb-0a1b2c3d4e5f60711"

  # From terraform-aws-network-firewall outputs
  firewall_endpoint_ids_by_az = {
    "ap-south-1a" = "vpce-0a1b2c3d4e5f60711"
    "ap-south-1b" = "vpce-0a1b2c3d4e5f60722"
    "ap-south-1c" = "vpce-0a1b2c3d4e5f60733"
  }

  # Mandatory flow logs to central S3 archive
  flow_logs_s3_bucket_arn = "arn:aws:s3:::devotica-log-archive-ap-south-1"

  # Required because NAT (internet egress) is on by default: routes return traffic
  # back through the firewall to the Transit Gateway.
  spoke_cidrs = ["10.0.0.0/8"]

  tags = {
    Project    = "network-foundation"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "network-infra"
  }
}
