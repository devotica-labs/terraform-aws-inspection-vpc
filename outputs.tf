output "vpc_id" {
  description = "ID of the inspection VPC."
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "CIDR block of the inspection VPC."
  value       = aws_vpc.this.cidr_block
}

output "tgw_subnet_ids" {
  description = "List of TGW attachment subnet IDs, in the same order as availability_zones."
  value       = aws_subnet.tgw[*].id
}

output "tgw_subnet_ids_by_az" {
  description = "Map of AZ name to TGW attachment subnet ID."
  value       = local.tgw_subnet_ids_by_az
}

output "firewall_subnet_ids" {
  description = "List of Network Firewall subnet IDs, in the same order as availability_zones. Pass to terraform-aws-network-firewall as subnet_ids."
  value       = aws_subnet.firewall[*].id
}

output "firewall_subnet_ids_by_az" {
  description = "Map of AZ name to Network Firewall subnet ID."
  value       = local.firewall_subnet_ids_by_az
}

output "nat_subnet_ids" {
  description = "List of NAT Gateway subnet IDs, in the same order as availability_zones. Empty when enable_nat_gateway = false."
  value       = aws_subnet.nat[*].id
}

output "subnet_cidrs_by_tier" {
  description = "Planned subnet CIDRs per tier (tgw, firewall, nat), in availability_zones order. NAT CIDRs are reserved even when NAT is disabled."
  value = {
    tgw      = local.tgw_subnet_cidrs
    firewall = local.firewall_subnet_cidrs
    nat      = local.nat_subnet_cidrs
  }
}

output "nat_gateway_ids" {
  description = "List of NAT Gateway IDs. Empty when enable_nat_gateway = false."
  value       = aws_nat_gateway.this[*].id
}

output "nat_gateway_ids_by_az" {
  description = "Map of AZ name to NAT Gateway ID. Empty map when enable_nat_gateway = false."
  value       = local.nat_gateway_ids_by_az
}

output "nat_public_ips" {
  description = "List of Elastic IP addresses assigned to NAT Gateways (the hub's egress IPs, for partner allow-lists). Empty when enable_nat_gateway = false."
  value       = aws_eip.nat[*].public_ip
}

output "internet_gateway_id" {
  description = "ID of the Internet Gateway. Null when enable_nat_gateway = false."
  value       = try(aws_internet_gateway.this[0].id, null)
}

output "tgw_attachment_id" {
  description = "ID of the Transit Gateway VPC attachment. Register it in terraform-aws-transit-gateway as an external attachment so spoke default routes can target it."
  value       = aws_ec2_transit_gateway_vpc_attachment.this.id
}

output "tgw_route_table_ids_by_az" {
  description = "Map of AZ name to TGW attachment subnet route table ID."
  value       = { for i, az in var.availability_zones : az => aws_route_table.tgw[i].id }
}

output "firewall_route_table_ids_by_az" {
  description = "Map of AZ name to firewall subnet route table ID."
  value       = { for i, az in var.availability_zones : az => aws_route_table.firewall[i].id }
}

output "nat_route_table_ids_by_az" {
  description = "Map of AZ name to NAT subnet route table ID. Empty map when enable_nat_gateway = false."
  value       = var.enable_nat_gateway ? { for i, az in var.availability_zones : az => aws_route_table.nat[i].id } : {}
}

output "flow_log_s3_id" {
  description = "ID of the S3 VPC flow log resource."
  value       = aws_flow_log.s3.id
}

output "flow_log_cloudwatch_id" {
  description = "ID of the CloudWatch VPC flow log resource. Null when flow_logs_cloudwatch_enabled is false."
  value       = var.flow_logs_cloudwatch_enabled ? aws_flow_log.cloudwatch[0].id : null
}

output "alarm_arns" {
  description = "Map of alarm name to ARN for all CloudWatch alarms created by this module. Empty map when alarm_sns_topic_arn is not set or NAT is disabled."
  value = merge(
    { for az, a in aws_cloudwatch_metric_alarm.nat_error_port_allocation : "nat-error-port-allocation-${az}" => a.arn },
    { for az, a in aws_cloudwatch_metric_alarm.nat_connection_error : "nat-packets-drop-${az}" => a.arn },
  )
}
