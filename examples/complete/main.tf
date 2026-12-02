# Devotica terraform-aws-inspection-vpc — Complete Example
# All security-sensitive settings are enforced by the module and cannot be changed.
# Review each variable description before changing values for your environment.
#
# Every input set, for a regulated production hub. IDs and ARNs are illustrative.
# In a real stack, firewall_endpoint_ids_by_az = module.network_firewall.endpoint_ids_by_az,
# with the firewall deployed into module.inspection_vpc.firewall_subnet_ids (README
# "Deployment guide").

provider "aws" {
  region = "ap-south-1"
}

module "inspection_vpc" {
  source = "../.."

  name        = "inspection-mumbai"
  environment = "prod"

  # /23 from a dedicated inspection range; never overlaps spoke space.
  vpc_cidr           = "100.64.0.0/23"
  availability_zones = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

  # Subnet sizing (defaults shown): /27 TGW and firewall subnets, /26 NAT subnets.
  tgw_subnet_newbits      = 4
  firewall_subnet_newbits = 4
  nat_subnet_newbits      = 3

  # From terraform-aws-transit-gateway outputs
  transit_gateway_id              = "tgw-0a1b2c3d4e5f60718"
  transit_gateway_route_table_id  = "tgw-rtb-0a1b2c3d4e5f60711" # route_table_ids["inspection"]
  tgw_propagation_route_table_ids = []                          # inspection VPCs normally propagate nowhere

  # From terraform-aws-network-firewall outputs (endpoint_ids_by_az)
  firewall_endpoint_ids_by_az = {
    "ap-south-1a" = "vpce-0a1b2c3d4e5f60711"
    "ap-south-1b" = "vpce-0a1b2c3d4e5f60722"
    "ap-south-1c" = "vpce-0a1b2c3d4e5f60733"
  }

  # Every spoke VPC and on-premises range behind the hub, listed for auditability.
  spoke_cidrs = ["10.10.0.0/16", "10.20.0.0/16", "10.30.0.0/16", "192.168.0.0/16"]

  # Inspected internet egress: one NAT Gateway per AZ.
  enable_nat_gateway = true

  # Flow logs: S3 archive (always) plus encrypted CloudWatch for live queries.
  flow_logs_s3_bucket_arn             = "arn:aws:s3:::devotica-log-archive-ap-south-1"
  flow_logs_s3_prefix                 = "vpc/inspection-mumbai/"
  flow_logs_cloudwatch_enabled        = true
  flow_logs_cloudwatch_retention_days = 365
  kms_key_arn                         = "arn:aws:kms:ap-south-1:111122223333:key/0a1b2c3d-7777-8888-9999-000011112222"

  alarm_sns_topic_arn = "arn:aws:sns:ap-south-1:111122223333:network-alerts"

  tags = {
    Project    = "network-foundation"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "network-infra"
  }
}
