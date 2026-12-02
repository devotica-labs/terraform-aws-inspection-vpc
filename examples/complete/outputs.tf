output "vpc_id" {
  description = "Inspection VPC ID."
  value       = module.inspection_vpc.vpc_id
}

output "vpc_cidr" {
  description = "Inspection VPC CIDR."
  value       = module.inspection_vpc.vpc_cidr
}

output "subnet_cidrs_by_tier" {
  description = "Planned subnet CIDRs per tier."
  value       = module.inspection_vpc.subnet_cidrs_by_tier
}

output "tgw_subnet_ids_by_az" {
  description = "TGW attachment subnets by AZ."
  value       = module.inspection_vpc.tgw_subnet_ids_by_az
}

output "firewall_subnet_ids" {
  description = "Firewall subnets — the Network Firewall's subnet_ids input."
  value       = module.inspection_vpc.firewall_subnet_ids
}

output "nat_gateway_ids_by_az" {
  description = "NAT Gateways by AZ."
  value       = module.inspection_vpc.nat_gateway_ids_by_az
}

output "nat_public_ips" {
  description = "Hub egress IPs, for partner allow-lists."
  value       = module.inspection_vpc.nat_public_ips
}

output "tgw_attachment_id" {
  description = "Inspection attachment — register in the Transit Gateway module as an external attachment."
  value       = module.inspection_vpc.tgw_attachment_id
}

output "tgw_route_table_ids_by_az" {
  description = "TGW attachment subnet route tables by AZ."
  value       = module.inspection_vpc.tgw_route_table_ids_by_az
}

output "firewall_route_table_ids_by_az" {
  description = "Firewall subnet route tables by AZ."
  value       = module.inspection_vpc.firewall_route_table_ids_by_az
}

output "flow_log_ids" {
  description = "S3 and CloudWatch flow log IDs."
  value = {
    s3         = module.inspection_vpc.flow_log_s3_id
    cloudwatch = module.inspection_vpc.flow_log_cloudwatch_id
  }
}

output "alarm_arns" {
  description = "NAT Gateway alarm ARNs."
  value       = module.inspection_vpc.alarm_arns
}
