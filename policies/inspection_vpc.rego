# Evaluate against `terraform show -json` plan output:
#   conftest test plan.json --policy policies --namespace inspection_vpc
package inspection_vpc
import rego.v1

required_tags := {"ManagedBy", "Module", "Environment", "Project", "Owner", "CostCenter"}

resources := [rc | some rc in input.resource_changes; rc.mode == "managed"; rc.change.after != null]

vpcs := [rc | some rc in resources; rc.type == "aws_vpc"]

environment(rc) := object.get(object.get(rc.change.after, "tags", {}), "Environment", "")

regulated_environments := {"prod", "staging"}

# Tags the module sets itself (locals.common_tags). Environment comes from
# var.environment, which is validated. Project, Owner and CostCenter come from the
# caller's var.tags and nothing enforces them.
module_tags := {"ManagedBy", "Module", "Environment"}

# A value only known at apply is left out of change.after and marked true in
# change.after_unknown. A missing or null attribute that is NOT marked unknown is
# genuinely unset.
unknown(rc, attr) if object.get(object.get(rc.change, "after_unknown", {}), attr, false) == true

# Any unknown tag value makes the whole tags map unknown in plan JSON; a single tag
# can also be marked unknown on its own.
tag_unknown(rc, _) if unknown(rc, "tags")

tag_unknown(rc, tag) if {
	tags_unknown := object.get(object.get(rc.change, "after_unknown", {}), "tags", {})
	is_object(tags_unknown)
	object.get(tags_unknown, tag, false) == true
}

# A tag counts as set only when it is a non-empty string. A null tags map or a null
# tag value is not set (object.get on a null map is undefined, so the old
# `== ""` comparison never fired for those).
tag_set(after, tag) if {
	value := object.get(object.get(after, "tags", {}), tag, null)
	is_string(value)
	value != ""
}

# AWS provider 6.x can report boolean flags as strings in plan JSON. Accept both forms.
flag_true(after, attr) if object.get(after, attr, null) in {true, "true"}

# 1. At least one VPC in plan
deny contains "No VPC in plan" if {
	count(vpcs) == 0
}

# 2. Required tags on VPC, subnets, NAT gateways and the TGW attachment
deny contains sprintf("%s missing tag %s", [rc.address, key]) if {
	some rc in resources
	rc.type in {"aws_vpc", "aws_subnet", "aws_nat_gateway", "aws_ec2_transit_gateway_vpc_attachment"}
	some key in required_tags
	not tag_set(rc.change.after, key)
	not module_tag_unknown(rc, key)
}

# A module-set tag only known at apply counts as set; a caller tag (Project, Owner,
# CostCenter) only known at apply is still denied, because nothing enforces it.
module_tag_unknown(rc, key) if {
	key in module_tags
	tag_unknown(rc, key)
}

# 3. DNS support must be enabled (true or "true"). The module hardcodes
#    enable_dns_support = true, so a value only known at apply is not denied.
deny contains sprintf("%s: enable_dns_support must be true", [rc.address]) if {
	some rc in vpcs
	not flag_true(rc.change.after, "enable_dns_support")
	not unknown(rc, "enable_dns_support")
}

# 4. No public subnets (map_public_ip_on_launch must be false for all subnets)
deny contains sprintf("%s: subnets must not auto-assign public IPs", [rc.address]) if {
	some rc in resources
	rc.type == "aws_subnet"
	flag_true(rc.change.after, "map_public_ip_on_launch")
}

# 5. Flow logs must exist
deny contains sprintf("%s: VPC flow logs are required in %s", [rc.address, environment(rc)]) if {
	some rc in vpcs
	environment(rc) in regulated_environments
	count([fl | some fl in resources; fl.type == "aws_flow_log"]) == 0
}

# 6. TGW attachment must have appliance mode enabled. The module hardcodes
#    appliance_mode_support = "enable", so a value only known at apply is not denied.
deny contains sprintf("%s: appliance_mode_support must be enable for inspection VPC attachments", [rc.address]) if {
	some rc in resources
	rc.type == "aws_ec2_transit_gateway_vpc_attachment"
	object.get(rc.change.after, "appliance_mode_support", null) != "enable"
	not unknown(rc, "appliance_mode_support")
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
