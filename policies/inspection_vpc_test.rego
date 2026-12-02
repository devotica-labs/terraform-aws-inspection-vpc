package inspection_vpc
import rego.v1

good_tags(env) := {"ManagedBy": "devotica-terraform", "Module": "terraform-aws-inspection-vpc", "Environment": env, "Project": "p", "Owner": "o", "CostCenter": "c"}

vpc(env, overrides) := {
	"address": "module.ivpc.aws_vpc.this", "type": "aws_vpc", "mode": "managed",
	"change": {"after": object.union({"enable_dns_support": true, "tags": good_tags(env)}, overrides)},
}

subnet(overrides) := {
	"address": "module.ivpc.aws_subnet.firewall[0]", "type": "aws_subnet", "mode": "managed",
	"change": {"after": object.union({"map_public_ip_on_launch": false, "tags": good_tags("prod")}, overrides)},
}

attachment(overrides) := {
	"address": "module.ivpc.aws_ec2_transit_gateway_vpc_attachment.this", "type": "aws_ec2_transit_gateway_vpc_attachment", "mode": "managed",
	"change": {"after": object.union({"appliance_mode_support": "enable", "tags": good_tags("prod")}, overrides)},
}

nat := {"address": "module.ivpc.aws_nat_gateway.this[0]", "type": "aws_nat_gateway", "mode": "managed", "change": {"after": {"tags": good_tags("prod")}}}

flow_log := {"address": "module.ivpc.aws_flow_log.s3", "type": "aws_flow_log", "mode": "managed", "change": {"after": {}}}

alarm := {"address": "module.ivpc.aws_cloudwatch_metric_alarm.nat_error_port_allocation[\"ap-south-1a\"]", "type": "aws_cloudwatch_metric_alarm", "mode": "managed", "change": {"after": {}}}

compliant := {"resource_changes": [vpc("prod", {}), subnet({}), attachment({}), nat, flow_log, alarm]}

test_compliant_prod_plan_passes if {
	count(deny) == 0 with input as compliant
	count(warn) == 0 with input as compliant
}

# Rule 1
test_empty_plan_denied if {
	"No VPC in plan" in deny with input as {"resource_changes": []}
}

# Rule 2
test_missing_tag_on_subnet_denied if {
	"module.ivpc.aws_subnet.firewall[0] missing tag Owner" in deny with input as {"resource_changes": [vpc("prod", {}), subnet({"tags": object.remove(good_tags("prod"), ["Owner"])}), attachment({}), nat, flow_log, alarm]}
}

test_missing_tag_on_attachment_denied if {
	"module.ivpc.aws_ec2_transit_gateway_vpc_attachment.this missing tag Project" in deny with input as {"resource_changes": [vpc("prod", {}), attachment({"tags": object.remove(good_tags("prod"), ["Project"])}), flow_log]}
}

# Rule 3
test_dns_disabled_denied if {
	"module.ivpc.aws_vpc.this: enable_dns_support must be true" in deny with input as {"resource_changes": [vpc("prod", {"enable_dns_support": false}), flow_log]}
}

# Rule 4
test_public_subnet_denied if {
	"module.ivpc.aws_subnet.firewall[0]: subnets must not auto-assign public IPs" in deny with input as {"resource_changes": [vpc("prod", {}), subnet({"map_public_ip_on_launch": true}), flow_log]}
}

# Rule 5
test_prod_without_flow_logs_denied if {
	"module.ivpc.aws_vpc.this: VPC flow logs are required in prod" in deny with input as {"resource_changes": [vpc("prod", {})]}
}

test_dev_without_flow_logs_allowed if {
	count(deny) == 0 with input as {"resource_changes": [vpc("dev", {})]}
}

# Rule 6
test_appliance_mode_off_denied if {
	"module.ivpc.aws_ec2_transit_gateway_vpc_attachment.this: appliance_mode_support must be enable for inspection VPC attachments" in deny with input as {"resource_changes": [vpc("prod", {}), attachment({"appliance_mode_support": "disable"}), flow_log]}
}

# Rule 7
test_prod_without_nat_warns if {
	"module.ivpc.aws_vpc.this: no NAT Gateway in prod — confirm this hub has no internet egress path" in warn with input as {"resource_changes": [vpc("prod", {}), attachment({}), flow_log, alarm]}
}

# Rule 8
test_prod_without_alarms_warns if {
	"module.ivpc.aws_vpc.this: no CloudWatch alarms in prod — confirm monitoring coverage" in warn with input as {"resource_changes": [vpc("prod", {}), attachment({}), nat, flow_log]}
}
