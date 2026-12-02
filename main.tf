# terraform-aws-inspection-vpc
#
# Creates a complete, wired inspection VPC for centralized hub/spoke inspection.
# This module takes the outputs of terraform-aws-transit-gateway and
# terraform-aws-network-firewall as inputs and wires them together.
#
# Traffic flow (spoke to spoke, east-west):
#   Spoke VPC → TGW (spoke route table: 0.0.0.0/0 → inspection attachment)
#   → TGW attachment subnet (AZ-x)
#   → TGW attachment route table: 0.0.0.0/0 → firewall endpoint (AZ-x)   ← SAME AZ mandatory
#   → Network Firewall inspects traffic
#   → firewall subnet route table: spoke CIDR → TGW
#   → TGW (inspection route table) → destination spoke VPC
#
# Traffic flow (egress to internet):
#   Spoke VPC → TGW → TGW attachment subnet (AZ-x) → firewall endpoint (AZ-x)
#   → firewall subnet route table: 0.0.0.0/0 → NAT Gateway (AZ-x)
#   → NAT subnet route table: 0.0.0.0/0 → Internet Gateway → internet
#   Return: internet → IGW → NAT Gateway (de-NAT to the spoke address)
#   → NAT subnet route table: spoke CIDR → firewall endpoint (AZ-x)        ← SAME AZ mandatory
#   → firewall subnet route table: spoke CIDR → TGW → spoke VPC
#
# The firewall therefore sees both directions of every egress flow with the original
# spoke address, before NAT on the way out and after de-NAT on the way back.
#
# No IGW edge (ingress routing) table is created. Internet return traffic is addressed
# to the NAT Gateway, and the NAT subnet route above already sends it through the
# firewall after de-NAT. An edge route sending the NAT subnet CIDR to the firewall
# would show the firewall the return half of a flow it never saw leave (internet →
# NAT private IP) and, under strict-order default-deny with stream exception DROP,
# the firewall would drop it. Edge routing belongs to designs with public-facing
# workloads or NAT in front of the firewall, which this module does not build.
#
# AZ symmetry is mandatory. If traffic enters via AZ-a, it must return via AZ-a.
# Appliance mode on the TGW attachment guarantees this on the TGW side; the per-AZ
# route tables here guarantee it inside the VPC.

################################################################################
# VPC and subnet tiers
################################################################################

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(local.common_tags, { Name = var.name })

  lifecycle {
    precondition {
      condition     = local.subnet_plan_fits
      error_message = "vpc_cidr is too small for ${local.az_count} AZs with the configured tgw/firewall/nat newbits. Use a larger vpc_cidr or smaller newbits."
    }
    precondition {
      condition     = local.vpc_prefix_length + var.tgw_subnet_newbits <= 28 && local.vpc_prefix_length + var.firewall_subnet_newbits <= 28 && local.vpc_prefix_length + var.nat_subnet_newbits <= 28
      error_message = "Every subnet tier must be /28 or larger (vpc prefix length + newbits <= 28)."
    }
    precondition {
      condition     = !var.enable_nat_gateway || length(var.spoke_cidrs) > 0
      error_message = "spoke_cidrs is required when enable_nat_gateway = true: without it, return traffic from the firewall and NAT subnets has no route back to the Transit Gateway."
    }
  }
}

# Remove every rule from the default security group so nothing can use it by accident.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  # Explicitly empty: Terraform removes every rule AWS created by default.
  ingress = []
  egress  = []

  tags = merge(local.common_tags, { Name = "${var.name}-default-deny" })
}

resource "aws_subnet" "tgw" {
  count = local.az_count

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.tgw_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = false
  tags                    = merge(local.common_tags, { Name = "${var.name}-tgw-${var.availability_zones[count.index]}", Tier = "tgw-attachment" })
}

resource "aws_subnet" "firewall" {
  count = local.az_count

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.firewall_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = false
  tags                    = merge(local.common_tags, { Name = "${var.name}-firewall-${var.availability_zones[count.index]}", Tier = "firewall" })
}

resource "aws_subnet" "nat" {
  count = var.enable_nat_gateway ? local.az_count : 0

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.nat_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = false
  tags                    = merge(local.common_tags, { Name = "${var.name}-nat-${var.availability_zones[count.index]}", Tier = "nat" })
}

################################################################################
# Internet egress (only when enable_nat_gateway = true)
################################################################################

resource "aws_internet_gateway" "this" {
  count = var.enable_nat_gateway ? 1 : 0

  vpc_id = aws_vpc.this.id
  tags   = merge(local.common_tags, { Name = var.name })
}

resource "aws_eip" "nat" {
  count = var.enable_nat_gateway ? local.az_count : 0

  domain = "vpc"
  tags   = merge(local.common_tags, { Name = "${var.name}-nat-${var.availability_zones[count.index]}" })

  depends_on = [aws_internet_gateway.this]
}

resource "aws_nat_gateway" "this" {
  count = var.enable_nat_gateway ? local.az_count : 0

  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.nat[count.index].id
  tags          = merge(local.common_tags, { Name = "${var.name}-${var.availability_zones[count.index]}" })

  depends_on = [aws_internet_gateway.this]
}

################################################################################
# Transit Gateway attachment
################################################################################

resource "aws_ec2_transit_gateway_vpc_attachment" "this" {
  transit_gateway_id = var.transit_gateway_id
  vpc_id             = aws_vpc.this.id
  subnet_ids         = aws_subnet.tgw[*].id

  # Mandatory for an inspection VPC: keeps both directions of a flow in one AZ.
  appliance_mode_support = "enable"
  dns_support            = "enable"

  transit_gateway_default_route_table_association = false
  transit_gateway_default_route_table_propagation = false

  tags = merge(local.common_tags, { Name = var.name })
}

resource "aws_ec2_transit_gateway_route_table_association" "this" {
  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.this.id
  transit_gateway_route_table_id = var.transit_gateway_route_table_id
}

resource "aws_ec2_transit_gateway_route_table_propagation" "this" {
  for_each = toset(var.tgw_propagation_route_table_ids)

  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.this.id
  transit_gateway_route_table_id = each.value
}

################################################################################
# TGW attachment subnet route tables — one per AZ
################################################################################

resource "aws_route_table" "tgw" {
  count = local.az_count

  vpc_id = aws_vpc.this.id
  tags   = merge(local.common_tags, { Name = "${var.name}-tgw-${var.availability_zones[count.index]}", Tier = "tgw-attachment" })
}

# The most critical route: traffic arriving from the TGW in AZ-x goes to the firewall
# endpoint in AZ-x. A cross-AZ target would break symmetry and the firewall would drop
# the return half of the flow.
resource "aws_route" "tgw_to_firewall" {
  count = local.az_count

  route_table_id         = aws_route_table.tgw[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  vpc_endpoint_id        = lookup(var.firewall_endpoint_ids_by_az, var.availability_zones[count.index], null)

  lifecycle {
    precondition {
      condition     = length(local.az_missing_endpoint) == 0
      error_message = "firewall_endpoint_ids_by_az is missing entries for these AZs: ${join(", ", local.az_missing_endpoint)}. Every AZ in availability_zones must have a firewall endpoint."
    }
  }
}

resource "aws_route_table_association" "tgw" {
  count = local.az_count

  subnet_id      = aws_subnet.tgw[count.index].id
  route_table_id = aws_route_table.tgw[count.index].id
}

################################################################################
# Firewall subnet route tables — one per AZ (traffic leaving the firewall)
################################################################################

resource "aws_route_table" "firewall" {
  count = local.az_count

  vpc_id = aws_vpc.this.id
  tags   = merge(local.common_tags, { Name = "${var.name}-firewall-${var.availability_zones[count.index]}", Tier = "firewall" })
}

# Inspected internet-bound traffic leaves through the NAT Gateway in the same AZ.
resource "aws_route" "firewall_to_nat" {
  count = var.enable_nat_gateway ? local.az_count : 0

  route_table_id         = aws_route_table.firewall[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[count.index].id
}

# Inspected traffic for spoke networks goes back to the TGW (inspection route table).
resource "aws_route" "firewall_spoke_to_tgw" {
  for_each = local.az_spoke_pairs

  route_table_id         = aws_route_table.firewall[each.value.az_index].id
  destination_cidr_block = each.value.cidr
  transit_gateway_id     = var.transit_gateway_id

  depends_on = [aws_ec2_transit_gateway_vpc_attachment.this]
}

# East-west-only hub with no spoke list: everything inspected goes back to the TGW.
resource "aws_route" "firewall_default_to_tgw" {
  count = length(var.spoke_cidrs) == 0 && !var.enable_nat_gateway ? local.az_count : 0

  route_table_id         = aws_route_table.firewall[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  transit_gateway_id     = var.transit_gateway_id

  depends_on = [aws_ec2_transit_gateway_vpc_attachment.this]
}

resource "aws_route_table_association" "firewall" {
  count = local.az_count

  subnet_id      = aws_subnet.firewall[count.index].id
  route_table_id = aws_route_table.firewall[count.index].id
}

################################################################################
# NAT subnet route tables — one per AZ
################################################################################

resource "aws_route_table" "nat" {
  count = var.enable_nat_gateway ? local.az_count : 0

  vpc_id = aws_vpc.this.id
  tags   = merge(local.common_tags, { Name = "${var.name}-nat-${var.availability_zones[count.index]}", Tier = "nat" })
}

resource "aws_route" "nat_to_igw" {
  count = var.enable_nat_gateway ? local.az_count : 0

  route_table_id         = aws_route_table.nat[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this[0].id
}

# Return path symmetry for egress: after the NAT Gateway de-NATs a reply, the packet
# is addressed to a spoke. Send it to the firewall endpoint in the same AZ so the
# firewall sees the return half of the flow it inspected on the way out.
resource "aws_route" "nat_spoke_to_firewall" {
  for_each = var.enable_nat_gateway ? local.az_spoke_pairs : {}

  route_table_id         = aws_route_table.nat[each.value.az_index].id
  destination_cidr_block = each.value.cidr
  vpc_endpoint_id        = lookup(var.firewall_endpoint_ids_by_az, var.availability_zones[each.value.az_index], null)

  lifecycle {
    precondition {
      condition     = length(local.az_missing_endpoint) == 0
      error_message = "firewall_endpoint_ids_by_az is missing entries for these AZs: ${join(", ", local.az_missing_endpoint)}. Every AZ in availability_zones must have a firewall endpoint."
    }
  }
}

resource "aws_route_table_association" "nat" {
  count = var.enable_nat_gateway ? local.az_count : 0

  subnet_id      = aws_subnet.nat[count.index].id
  route_table_id = aws_route_table.nat[count.index].id
}

################################################################################
# VPC flow logs — S3 always, CloudWatch optional
################################################################################

resource "aws_flow_log" "s3" {
  vpc_id                   = aws_vpc.this.id
  traffic_type             = "ALL"
  log_destination_type     = "s3"
  log_destination          = "${var.flow_logs_s3_bucket_arn}/${var.flow_logs_s3_prefix}"
  log_format               = local.vpc_flow_log_format
  max_aggregation_interval = 60

  # Parquet with Hive-compatible hourly partitions keeps Athena queries cheap.
  destination_options {
    file_format                = "parquet"
    hive_compatible_partitions = true
    per_hour_partition         = true
  }

  tags = merge(local.common_tags, { Name = "${var.name}-s3" })
}

resource "aws_cloudwatch_log_group" "flow_logs" {
  count = var.flow_logs_cloudwatch_enabled ? 1 : 0

  name              = "/aws/vpc/flow-logs/${var.name}"
  retention_in_days = var.flow_logs_cloudwatch_retention_days
  kms_key_id        = var.kms_key_arn
  tags              = local.common_tags

  lifecycle {
    precondition {
      condition     = var.kms_key_arn != null
      error_message = "kms_key_arn is required when flow_logs_cloudwatch_enabled = true."
    }
  }
}

resource "aws_iam_role" "flow_logs" {
  count = var.flow_logs_cloudwatch_enabled ? 1 : 0

  name = "${var.name}-vpc-flow-logs"

  # Confused-deputy protection: only flow logs owned by this account may assume the role.
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current[0].account_id }
        ArnLike      = { "aws:SourceArn" = "arn:${data.aws_partition.current.partition}:ec2:${data.aws_region.current.region}:${data.aws_caller_identity.current[0].account_id}:vpc-flow-log/*" }
      }
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy" "flow_logs" {
  count = var.flow_logs_cloudwatch_enabled ? 1 : 0

  name = "${var.name}-vpc-flow-logs"
  role = aws_iam_role.flow_logs[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogGroups",
        "logs:DescribeLogStreams",
      ]
      Resource = [aws_cloudwatch_log_group.flow_logs[0].arn, "${aws_cloudwatch_log_group.flow_logs[0].arn}:*"]
    }]
  })
}

resource "aws_flow_log" "cloudwatch" {
  count = var.flow_logs_cloudwatch_enabled ? 1 : 0

  vpc_id                   = aws_vpc.this.id
  traffic_type             = "ALL"
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.flow_logs[0].arn
  iam_role_arn             = aws_iam_role.flow_logs[0].arn
  log_format               = local.vpc_flow_log_format
  max_aggregation_interval = 60

  tags = merge(local.common_tags, { Name = "${var.name}-cloudwatch" })
}
