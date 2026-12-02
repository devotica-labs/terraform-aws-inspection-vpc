# Plan-only unit tests. Mock provider only: no AWS credentials or API calls.
# There is no integration suite in tests/, so a plain `terraform test` never
# creates real resources.

mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  name                           = "ivpc-test"
  environment                    = "prod"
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
  spoke_cidrs             = ["10.1.0.0/16", "10.2.0.0/16"]
  tags = {
    Project    = "network-foundation"
    Owner      = "platform"
    CostCenter = "PLATFORM"
    Repo       = "terraform-aws-inspection-vpc"
  }
}

run "secure_baseline" {
  command = plan
  assert {
    condition     = aws_vpc.this.enable_dns_support && aws_vpc.this.enable_dns_hostnames
    error_message = "DNS support and hostnames must be enabled."
  }
  assert {
    condition     = alltrue([for s in concat(aws_subnet.tgw, aws_subnet.firewall, aws_subnet.nat) : !s.map_public_ip_on_launch])
    error_message = "No subnet may auto-assign public IPs."
  }
  assert {
    condition     = aws_flow_log.s3.traffic_type == "ALL" && aws_flow_log.s3.log_destination_type == "s3" && aws_flow_log.s3.log_destination == "arn:aws:s3:::devotica-log-archive-ap-south-1/vpc-flow-logs/" && aws_flow_log.s3.max_aggregation_interval == 60
    error_message = "The S3 flow log is mandatory, logs ALL traffic, and uses the bucket plus default prefix."
  }
  assert {
    condition     = startswith(aws_flow_log.s3.log_format, "$${version} $${account-id} $${interface-id}") && strcontains(aws_flow_log.s3.log_format, "$${pkt-dstaddr}") && strcontains(aws_flow_log.s3.log_format, "$${traffic-path}")
    error_message = "The flow log format must be literal $${field} placeholders including packet-level and path fields."
  }
  assert {
    condition     = aws_ec2_transit_gateway_vpc_attachment.this.appliance_mode_support == "enable" && !aws_ec2_transit_gateway_vpc_attachment.this.transit_gateway_default_route_table_association && !aws_ec2_transit_gateway_vpc_attachment.this.transit_gateway_default_route_table_propagation
    error_message = "The TGW attachment must use appliance mode and no default routing."
  }
  assert {
    condition     = aws_ec2_transit_gateway_route_table_association.this.transit_gateway_route_table_id == var.transit_gateway_route_table_id
    error_message = "The attachment must associate with the inspection route table."
  }
  assert {
    condition     = length(aws_default_security_group.this.ingress) == 0 && length(aws_default_security_group.this.egress) == 0
    error_message = "The default security group must have no rules."
  }
  assert {
    condition     = aws_vpc.this.tags["ManagedBy"] == "devotica-terraform" && aws_vpc.this.tags["Module"] == "terraform-aws-inspection-vpc" && aws_vpc.this.tags["Environment"] == "prod"
    error_message = "Module tags must be applied."
  }
  assert {
    condition     = length(aws_flow_log.cloudwatch) == 0 && length(aws_iam_role.flow_logs) == 0
    error_message = "CloudWatch flow logs must be opt-in."
  }
}

run "az_symmetric_routing" {
  command = plan
  assert {
    condition = alltrue([
      for i, az in var.availability_zones :
      aws_route.tgw_to_firewall[i].vpc_endpoint_id == var.firewall_endpoint_ids_by_az[az] && aws_route.tgw_to_firewall[i].destination_cidr_block == "0.0.0.0/0"
    ])
    error_message = "Each TGW subnet route table must send 0.0.0.0/0 to the firewall endpoint in its own AZ."
  }
  assert {
    condition = alltrue([
      for k, r in aws_route.nat_spoke_to_firewall :
      r.vpc_endpoint_id == var.firewall_endpoint_ids_by_az[split("|", k)[0]]
    ])
    error_message = "NAT subnet return routes must target the firewall endpoint in the same AZ."
  }
  assert {
    condition     = length(aws_route_table.tgw) == 3 && length(aws_route_table.firewall) == 3 && length(aws_route_table.nat) == 3
    error_message = "One route table per tier per AZ."
  }
}

run "subnet_cidr_calculation" {
  command = plan
  assert {
    condition     = tolist(output.subnet_cidrs_by_tier.tgw) == tolist(["100.64.0.0/27", "100.64.0.32/27", "100.64.0.64/27"])
    error_message = "TGW subnets must be the first three /27 blocks."
  }
  assert {
    condition     = tolist(output.subnet_cidrs_by_tier.firewall) == tolist(["100.64.0.96/27", "100.64.0.128/27", "100.64.0.160/27"])
    error_message = "Firewall subnets must follow the TGW subnets."
  }
  assert {
    condition     = tolist(output.subnet_cidrs_by_tier.nat) == tolist(["100.64.0.192/26", "100.64.1.0/26", "100.64.1.64/26"])
    error_message = "NAT subnets must be aligned /26 blocks after the firewall subnets, inside the /23."
  }
  assert {
    condition     = tolist([for i, az in var.availability_zones : aws_subnet.firewall[i].availability_zone]) == tolist(var.availability_zones)
    error_message = "Subnets must follow availability_zones order."
  }
}

run "subnet_cidr_calculation_slash_24" {
  command = plan
  variables {
    vpc_cidr = "100.64.0.0/24"
  }
  assert {
    condition     = output.subnet_cidrs_by_tier.tgw[2] == "100.64.0.32/28" && output.subnet_cidrs_by_tier.firewall[2] == "100.64.0.80/28" && output.subnet_cidrs_by_tier.nat[2] == "100.64.0.160/27"
    error_message = "A /24 must fit 3 AZs: /28 TGW and firewall subnets and /27 NAT subnets without overlap."
  }
}

run "nat_gateway_per_az" {
  command = plan
  assert {
    condition     = length(aws_nat_gateway.this) == 3 && length(aws_eip.nat) == 3 && length(aws_internet_gateway.this) == 1
    error_message = "One NAT Gateway and EIP per AZ, and one IGW."
  }
  assert {
    condition     = length(aws_route.firewall_to_nat) == 3 && length(aws_route.nat_to_igw) == 3 && alltrue([for r in aws_route.firewall_to_nat : r.destination_cidr_block == "0.0.0.0/0"])
    error_message = "Firewall subnets must egress through NAT, and NAT subnets through the IGW."
  }
}

run "module_tags_cannot_be_overridden" {
  command = plan
  variables {
    tags = { ManagedBy = "someone-else", Module = "x", Environment = "dev", Project = "network-foundation" }
  }
  assert {
    condition     = aws_vpc.this.tags["ManagedBy"] == "devotica-terraform" && aws_vpc.this.tags["Module"] == "terraform-aws-inspection-vpc" && aws_vpc.this.tags["Environment"] == "prod"
    error_message = "Caller tags must not override module tags."
  }
  assert {
    condition     = aws_subnet.firewall[0].tags["ManagedBy"] == "devotica-terraform" && aws_subnet.firewall[0].tags["Project"] == "network-foundation" && aws_subnet.firewall[0].tags["Tier"] == "firewall"
    error_message = "Subnets must carry module tags, caller tags and their tier."
  }
}

run "no_nat_optional" {
  command = plan
  variables {
    enable_nat_gateway = false
    spoke_cidrs        = []
  }
  assert {
    condition     = length(aws_nat_gateway.this) == 0 && length(aws_eip.nat) == 0 && length(aws_internet_gateway.this) == 0 && length(aws_subnet.nat) == 0
    error_message = "No NAT, EIP, IGW or NAT subnets when NAT is disabled."
  }
  assert {
    condition     = length(aws_route.firewall_default_to_tgw) == 3 && alltrue([for r in aws_route.firewall_default_to_tgw : r.transit_gateway_id == var.transit_gateway_id])
    error_message = "Without NAT or spoke CIDRs, firewall subnets must send everything back to the TGW."
  }
  assert {
    condition     = output.internet_gateway_id == null && length(output.nat_gateway_ids) == 0 && length(output.alarm_arns) == 0
    error_message = "NAT-related outputs must be empty."
  }
}

run "no_nat_with_spokes" {
  command = plan
  variables {
    enable_nat_gateway = false
  }
  assert {
    condition     = length(aws_route.firewall_spoke_to_tgw) == 6 && length(aws_route.firewall_default_to_tgw) == 0 && length(aws_route.nat_spoke_to_firewall) == 0
    error_message = "With spokes and no NAT, only explicit spoke routes go back to the TGW."
  }
}

run "spoke_cidrs_routing" {
  command = plan
  assert {
    condition     = length(aws_route.firewall_spoke_to_tgw) == 6 && alltrue([for r in aws_route.firewall_spoke_to_tgw : r.transit_gateway_id == var.transit_gateway_id])
    error_message = "Every firewall subnet route table needs a TGW route for every spoke CIDR."
  }
  assert {
    condition     = toset([for r in aws_route.firewall_spoke_to_tgw : r.destination_cidr_block]) == toset(var.spoke_cidrs)
    error_message = "Spoke routes must cover exactly spoke_cidrs."
  }
  assert {
    condition     = length(aws_route.nat_spoke_to_firewall) == 6 && contains(keys(aws_route.nat_spoke_to_firewall), "ap-south-1b|10.2.0.0/16")
    error_message = "Every NAT subnet route table needs a firewall return route for every spoke CIDR."
  }
}

run "cloudwatch_flow_logs" {
  command = apply # Mock provider only: no AWS API calls.
  variables {
    flow_logs_cloudwatch_enabled = true
    kms_key_arn                  = "arn:aws:kms:ap-south-1:123456789012:key/11111111-1111-1111-1111-111111111111"
  }
  assert {
    condition     = aws_cloudwatch_log_group.flow_logs[0].name == "/aws/vpc/flow-logs/ivpc-test" && aws_cloudwatch_log_group.flow_logs[0].kms_key_id == var.kms_key_arn && aws_cloudwatch_log_group.flow_logs[0].retention_in_days == 365
    error_message = "The CloudWatch log group must be KMS-encrypted with 365-day default retention."
  }
  assert {
    condition     = jsondecode(aws_iam_role.flow_logs[0].assume_role_policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "123456789012"
    error_message = "The delivery role must be scoped with aws:SourceAccount."
  }
  assert {
    condition     = aws_flow_log.cloudwatch[0].iam_role_arn == aws_iam_role.flow_logs[0].arn && output.flow_log_cloudwatch_id != null
    error_message = "The CloudWatch flow log must deliver through the module role."
  }
}

run "alarms_created_when_sns_set" {
  command = plan
  variables {
    alarm_sns_topic_arn = "arn:aws:sns:ap-south-1:123456789012:network-alerts"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.nat_error_port_allocation) == 3 && length(aws_cloudwatch_metric_alarm.nat_connection_error) == 3
    error_message = "Two NAT alarms per AZ when alarm_sns_topic_arn is set."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.nat_error_port_allocation["ap-south-1a"].namespace == "AWS/NATGateway" && aws_cloudwatch_metric_alarm.nat_connection_error["ap-south-1c"].metric_name == "PacketsDropCount"
    error_message = "Alarms must use AWS/NATGateway metrics."
  }
}

run "tgw_propagation" {
  command = plan
  variables {
    tgw_propagation_route_table_ids = ["tgw-rtb-0aaaaaaaaaaaaaaa1"]
  }
  assert {
    condition     = length(aws_ec2_transit_gateway_route_table_propagation.this) == 1
    error_message = "Requested propagations must be created."
  }
}

# ---- negative tests --------------------------------------------------------

run "reject_public_vpc_cidr" {
  command = plan
  variables {
    vpc_cidr = "8.8.8.0/24"
  }
  expect_failures = [var.vpc_cidr]
}

run "reject_172_outside_private_range" {
  command = plan
  variables {
    vpc_cidr = "172.32.0.0/23"
  }
  expect_failures = [var.vpc_cidr]
}

run "reject_vpc_cidr_smaller_than_24" {
  command = plan
  variables {
    vpc_cidr = "100.64.0.0/25"
  }
  expect_failures = [var.vpc_cidr]
}

run "reject_single_az" {
  command = plan
  variables {
    availability_zones = ["ap-south-1a"]
  }
  expect_failures = [var.availability_zones]
}

run "reject_missing_firewall_endpoint" {
  command = plan
  variables {
    firewall_endpoint_ids_by_az = {
      "ap-south-1a" = "vpce-0aaaaaaaaaaaaaaa1"
      "ap-south-1b" = "vpce-0bbbbbbbbbbbbbbb2"
    }
  }
  expect_failures = [aws_route.tgw_to_firewall, aws_route.nat_spoke_to_firewall]
}

run "reject_cloudwatch_without_kms" {
  command = plan
  variables {
    flow_logs_cloudwatch_enabled = true
  }
  expect_failures = [aws_cloudwatch_log_group.flow_logs]
}

run "reject_invalid_tgw_id" {
  command = plan
  variables {
    transit_gateway_id = "tgw-xyz"
  }
  expect_failures = [var.transit_gateway_id]
}

run "reject_nat_without_spoke_cidrs" {
  command = plan
  variables {
    spoke_cidrs = []
  }
  expect_failures = [aws_vpc.this]
}

run "reject_subnets_smaller_than_28" {
  command = plan
  variables {
    vpc_cidr           = "100.64.0.0/24"
    tgw_subnet_newbits = 5
  }
  expect_failures = [aws_vpc.this]
}

run "reject_subnet_plan_that_does_not_fit" {
  command = plan
  variables {
    vpc_cidr           = "100.64.0.0/24"
    nat_subnet_newbits = 1
  }
  expect_failures = [aws_vpc.this]
}

run "reject_bucket_arn_with_path" {
  command = plan
  variables {
    flow_logs_s3_bucket_arn = "arn:aws:s3:::devotica-log-archive-ap-south-1/vpc"
  }
  expect_failures = [var.flow_logs_s3_bucket_arn]
}

run "reject_kms_alias" {
  command = plan
  variables {
    kms_key_arn = "alias/vpc-logs"
  }
  expect_failures = [var.kms_key_arn]
}

run "reject_unknown_environment" {
  command = plan
  variables {
    environment = "production"
  }
  expect_failures = [var.environment]
}
