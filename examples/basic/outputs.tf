output "vpc_id" {
  description = "Inspection VPC ID."
  value       = module.inspection_vpc.vpc_id
}

output "firewall_subnet_ids" {
  description = "Firewall subnets — the Network Firewall's subnet_ids input."
  value       = module.inspection_vpc.firewall_subnet_ids
}

output "tgw_attachment_id" {
  description = "Inspection attachment — register in the Transit Gateway module as an external attachment."
  value       = module.inspection_vpc.tgw_attachment_id
}
