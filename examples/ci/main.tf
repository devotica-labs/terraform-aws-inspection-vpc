# Devotica terraform-aws-inspection-vpc — CI Example
# All security-sensitive settings are enforced by the module and cannot be changed.
# Review each variable description before changing values for your environment.
#
# Offline plan fixture for the shared conftest job and policy.yml. NOT a deployment
# example. Placeholder IDs and credentials; the module makes no data-source API calls
# for this configuration, so `terraform plan` runs without AWS access.

provider "aws" {
  region                      = "ap-south-1"
  access_key                  = "not-a-real-aws-key"
  secret_key                  = "not-a-real-aws-secret"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

module "inspection_vpc" {
  source = "../.."

  name               = "ci-inspection"
  environment        = "prod"
  vpc_cidr           = "100.64.0.0/23"
  availability_zones = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

  transit_gateway_id             = "tgw-0123456789abcdef0"
  transit_gateway_route_table_id = "tgw-rtb-0123456789abcdef0"
  firewall_endpoint_ids_by_az = {
    "ap-south-1a" = "vpce-0aaaaaaaaaaaaaaa1"
    "ap-south-1b" = "vpce-0bbbbbbbbbbbbbbb2"
    "ap-south-1c" = "vpce-0ccccccccccccccc3"
  }

  flow_logs_s3_bucket_arn = "arn:aws:s3:::example-network-archive"
  spoke_cidrs             = ["10.0.0.0/8"]
  alarm_sns_topic_arn     = "arn:aws:sns:ap-south-1:111122223333:example-network-alerts"

  tags = {
    Project    = "network-foundation"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "https://github.com/devotica-labs/terraform-aws-inspection-vpc"
  }
}
