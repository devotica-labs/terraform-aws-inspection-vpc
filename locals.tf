locals {
  # Module-owned tags merged last — cannot be overridden by var.tags.
  common_tags = merge(var.tags, {
    ManagedBy   = "devotica-terraform"
    Module      = "terraform-aws-inspection-vpc"
    Environment = var.environment
  })

  az_count = length(var.availability_zones)

  # Subnet CIDRs. cidrsubnets() allocates each block sequentially and aligned, so
  # tiers with different sizes never overlap: all TGW subnets first, then all
  # firewall subnets, then all NAT subnets. NAT space is reserved even when NAT is
  # disabled, so enabling it later does not renumber the other tiers.
  subnet_newbits = concat(
    [for az in var.availability_zones : var.tgw_subnet_newbits],
    [for az in var.availability_zones : var.firewall_subnet_newbits],
    [for az in var.availability_zones : var.nat_subnet_newbits],
  )
  subnet_plan_fits = can(cidrsubnets(var.vpc_cidr, local.subnet_newbits...))
  subnet_plan      = local.subnet_plan_fits ? cidrsubnets(var.vpc_cidr, local.subnet_newbits...) : []

  tgw_subnet_cidrs      = slice(local.subnet_plan, 0, local.subnet_plan_fits ? local.az_count : 0)
  firewall_subnet_cidrs = slice(local.subnet_plan, local.subnet_plan_fits ? local.az_count : 0, local.subnet_plan_fits ? local.az_count * 2 : 0)
  nat_subnet_cidrs      = slice(local.subnet_plan, local.subnet_plan_fits ? local.az_count * 2 : 0, local.subnet_plan_fits ? local.az_count * 3 : 0)

  vpc_prefix_length = tonumber(split("/", var.vpc_cidr)[1])

  # Maps of AZ name to subnet ID for route table building.
  tgw_subnet_ids_by_az      = { for i, az in var.availability_zones : az => aws_subnet.tgw[i].id }
  firewall_subnet_ids_by_az = { for i, az in var.availability_zones : az => aws_subnet.firewall[i].id }
  nat_subnet_ids_by_az      = var.enable_nat_gateway ? { for i, az in var.availability_zones : az => aws_subnet.nat[i].id } : {}

  nat_gateway_ids_by_az = var.enable_nat_gateway ? {
    for i, az in var.availability_zones : az => aws_nat_gateway.this[i].id
  } : {}

  alarms_enabled = var.alarm_sns_topic_arn != null

  # Every AZ needs a firewall endpoint. When the map comes from the firewall module
  # in the same plan it is unknown until apply, so the check is deferred to apply.
  az_missing_endpoint = [
    for az in var.availability_zones :
    az if !contains(keys(var.firewall_endpoint_ids_by_az), az)
  ]

  # (AZ index, spoke CIDR) pairs, used for per-AZ spoke routes.
  az_spoke_pairs = {
    for pair in setproduct(range(local.az_count), var.spoke_cidrs) :
    "${var.availability_zones[pair[0]]}|${pair[1]}" => { az_index = pair[0], cidr = pair[1] }
  }

  # Every VPC flow log field (versions 2–5). $${...} escapes Terraform interpolation
  # so AWS receives the literal ${field}.
  vpc_flow_log_format = join(" ", [for f in [
    "version", "account-id", "interface-id", "srcaddr", "dstaddr", "srcport", "dstport",
    "protocol", "packets", "bytes", "start", "end", "action", "log-status",
    "vpc-id", "subnet-id", "instance-id", "tcp-flags", "type", "pkt-srcaddr", "pkt-dstaddr",
    "region", "az-id", "sublocation-type", "sublocation-id",
    "pkt-src-aws-service", "pkt-dst-aws-service", "flow-direction", "traffic-path",
  ] : "$${${f}}"])
}
