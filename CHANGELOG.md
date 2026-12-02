# Changelog

## [1.0.0] - 2026-12-02

### Added
- Initial release of terraform-aws-inspection-vpc.
- Complete inspection VPC with TGW attachment (appliance mode on), Network Firewall endpoint wiring, NAT Gateways, and AZ-symmetric route tables.
- Egress return path through the firewall: NAT subnet route tables send spoke CIDRs to the firewall endpoint in the same AZ, so the firewall sees both directions of every internet flow with the original spoke address.
- Sequential, non-overlapping subnet allocation per tier (`cidrsubnets`), with plan-time checks that the plan fits `vpc_cidr` and every subnet is /28 or larger.
- Default security group stripped of all rules.
- VPC flow logs to S3 (mandatory, Parquet, hourly partitions) and optional KMS-encrypted CloudWatch destination with a delivery role scoped by `aws:SourceAccount` and `aws:SourceArn`.
- OPA policies enforcing appliance mode, flow logs, no public subnets, DNS support and required tags.
- CloudWatch alarms for NAT Gateway error port allocation and packet drops (per AZ).
- Three examples: basic, complete, and ci (offline plan fixture).
- Designed to consume outputs from terraform-aws-transit-gateway and terraform-aws-network-firewall, composed in one root stack.
