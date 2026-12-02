# Evaluate against `terraform show -json` plan output:
#   conftest test plan.json --policy policies --namespace inspection_vpc
package inspection_vpc
import rego.v1

required_tags := {"ManagedBy", "Module", "Environment", "Project", "Owner", "CostCenter"}

resources := [rc | some rc in input.resource_changes; rc.mode == "managed"; rc.change.after != null]

vpcs := [rc | some rc in resources; rc.type == "aws_vpc"]

environment(rc) := object.get(object.get(rc.change.after, "tags", {}), "Environment", "")

regulated_environments := {"prod", "staging"}

# 1. At least one VPC in plan
deny contains "No VPC in plan" if {
	count(vpcs) == 0
}

# 2. Required tags on VPC, subnets, NAT gateways and the TGW attachment
deny contains sprintf("%s missing tag %s", [rc.address, key]) if {
	some rc in resources
	rc.type in {"aws_vpc", "aws_subnet", "aws_nat_gateway", "aws_ec2_transit_gateway_vpc_attachment"}
	some key in required_tags
	object.get(object.get(rc.change.after, "tags", {}), key, "") == ""
}

# 3. DNS support must be enabled
deny contains sprintf("%s: enable_dns_support must be true", [rc.address]) if {
	some rc in vpcs
	rc.change.after.enable_dns_support != true
}

# 4. No public subnets (map_public_ip_on_launch must be false for all subnets)
deny contains sprintf("%s: subnets must not auto-assign public IPs", [rc.address]) if {
	some rc in resources
	rc.type == "aws_subnet"
	rc.change.after.map_public_ip_on_launch == true
}

# 5. Flow logs must exist
deny contains sprintf("%s: VPC flow logs are required in %s", [rc.address, environment(rc)]) if {
	some rc in vpcs
	environment(rc) in regulated_environments
	count([fl | some fl in resources; fl.type == "aws_flow_log"]) == 0
}

# 6. TGW attachment must have appliance mode enabled
deny contains sprintf("%s: appliance_mode_support must be enable for inspection VPC attachments", [rc.address]) if {
	some rc in resources
	rc.type == "aws_ec2_transit_gateway_vpc_attachment"
	rc.change.after.appliance_mode_support != "enable"
}

# 7. Warn if no NAT gateway in prod (may be intentional for east-west only hubs)
warn contains sprintf("%s: no NAT Gateway in prod — confirm this hub has no internet egress path", [rc.address]) if {
	some rc in vpcs
	environment(rc) == "prod"
	count([ng | some ng in resources; ng.type == "aws_nat_gateway"]) == 0
}

# 8. Warn if no alarms in prod
warn contains sprintf("%s: no CloudWatch alarms in prod — confirm monitoring coverage", [rc.address]) if {
	some rc in vpcs
	environment(rc) == "prod"
	count([a | some a in resources; a.type == "aws_cloudwatch_metric_alarm"]) == 0
}
