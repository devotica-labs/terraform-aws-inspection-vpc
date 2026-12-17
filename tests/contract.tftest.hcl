# Contract tests — the module's public output interface. The Network Firewall and
# Transit Gateway stacks depend on these names and shapes; renaming one is a
# breaking change and needs a major version bump. Mock provider only: no AWS calls.

mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  name                           = "ivpc-test"
  vpc_cidr                       = "100.64.0.0/23"
  availability_zones             = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]
  transit_gateway_id             = "tgw-0123456789abcdef0"
  transit_gateway_route_table_id = "tgw-rtb-0123456789abcdef0"
  firewall_endpoint_ids_by_az = {
    "ap-south-1a" = "vpce-0aaaaaaaaaaaaaaa1"
    "ap-south-1b" = "vpce-0bbbbbbbbbbbbbbb2"
    "ap-south-1c" = "vpce-0ccccccccccccccc3"
  }
  flow_logs_s3_bucket_arn = "arn:aws:s3:::devotica-log-archive-ap-south-1"
  spoke_cidrs             = ["10.0.0.0/8"]
  alarm_sns_topic_arn     = "arn:aws:sns:ap-south-1:111122223333:network-alerts"
  tags                    = { Project = "network-foundation", Owner = "platform", CostCenter = "PLATFORM" }
}

run "output_contract" {
  command = apply # Mock provider only: no AWS API calls.

  assert {
    condition     = output.vpc_id == "vpc-0123456789abcdef0" && output.vpc_cidr == "100.64.0.0/23"
    error_message = "vpc_id and vpc_cidr must be strings from the VPC."
  }
  assert {
    condition     = length(output.tgw_subnet_ids) == 3 && length(output.firewall_subnet_ids) == 3 && length(output.nat_subnet_ids) == 3
    error_message = "Subnet ID lists must have one entry per AZ."
  }
  assert {
    condition     = toset(keys(output.tgw_subnet_ids_by_az)) == toset(var.availability_zones) && toset(keys(output.firewall_subnet_ids_by_az)) == toset(var.availability_zones)
    error_message = "Subnet maps must be keyed by AZ name."
  }
  assert {
    condition     = toset(keys(output.subnet_cidrs_by_tier)) == toset(["tgw", "firewall", "nat"])
    error_message = "subnet_cidrs_by_tier must be keyed tgw, firewall, nat."
  }
  assert {
    condition     = length(output.nat_gateway_ids) == 3 && toset(keys(output.nat_gateway_ids_by_az)) == toset(var.availability_zones) && output.nat_public_ips == ["203.0.113.10", "203.0.113.10", "203.0.113.10"]
    error_message = "NAT outputs must list one gateway and EIP per AZ."
  }
  assert {
    condition     = output.internet_gateway_id == "igw-0123456789abcdef0" && output.tgw_attachment_id == "tgw-attach-0123456789abcdef0"
    error_message = "IGW and TGW attachment IDs must be exposed."
  }
  assert {
    condition     = toset(keys(output.tgw_route_table_ids_by_az)) == toset(var.availability_zones) && toset(keys(output.firewall_route_table_ids_by_az)) == toset(var.availability_zones) && toset(keys(output.nat_route_table_ids_by_az)) == toset(var.availability_zones)
    error_message = "Route table maps must be keyed by AZ name."
  }
  assert {
    condition     = output.flow_log_s3_id == "fl-0123456789abcdef0" && output.flow_log_cloudwatch_id == null
    error_message = "Flow log outputs changed."
  }
  assert {
    condition     = length(output.alarm_arns) == 6 && contains(keys(output.alarm_arns), "nat-error-port-allocation-ap-south-1a") && contains(keys(output.alarm_arns), "nat-packets-drop-ap-south-1c")
    error_message = "alarm_arns must be keyed by alarm kind and AZ."
  }
}
