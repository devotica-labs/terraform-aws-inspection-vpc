package inspection_vpc
import rego.v1

good_tags(env) := {"ManagedBy": "devotica-terraform", "Module": "terraform-aws-inspection-vpc", "Environment": env, "Project": "p", "Owner": "o", "CostCenter": "c"}

# Replaces each top-level key of base that extra names. object.union alone merges
# nested objects, so {"tags": <tags without Owner>} would keep Owner and a
# missing-tag case could never be built.
override(base, extra) := object.union(object.remove(base, object.keys(extra)), extra)

vpc(env, overrides) := {
	"address": "module.ivpc.aws_vpc.this", "type": "aws_vpc", "mode": "managed",
	"change": {"after": override({"enable_dns_support": true, "tags": good_tags(env)}, overrides)},
}

subnet(overrides) := {
	"address": "module.ivpc.aws_subnet.firewall[0]", "type": "aws_subnet", "mode": "managed",
	"change": {"after": override({"map_public_ip_on_launch": false, "tags": good_tags("prod")}, overrides)},
}

attachment(overrides) := {
	"address": "module.ivpc.aws_ec2_transit_gateway_vpc_attachment.this", "type": "aws_ec2_transit_gateway_vpc_attachment", "mode": "managed",
	"change": {"after": override({"appliance_mode_support": "enable", "tags": good_tags("prod")}, overrides)},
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

# A resource change whose `unknown` (change.after_unknown) marks attributes known
# only at apply. Unknown attributes are absent from change.after, as in real plan JSON.
rc_unknown(address, type, after, unknown) := {"address": address, "type": type, "mode": "managed", "change": {"after": after, "after_unknown": unknown}}

vpc_addr := "module.ivpc.aws_vpc.this"

subnet_addr := "module.ivpc.aws_subnet.firewall[0]"

attachment_addr := "module.ivpc.aws_ec2_transit_gateway_vpc_attachment.this"

# Rule 2 — null tags and tags only known at apply
test_null_tags_map_denied if {
	count([m | some m in deny; startswith(m, "module.ivpc.aws_subnet.firewall[0] missing tag")]) == 6 with input as {"resource_changes": [vpc("prod", {}), subnet({"tags": null}), flow_log]}
}

test_null_tag_value_denied if {
	"module.ivpc.aws_subnet.firewall[0] missing tag Owner" in deny with input as {"resource_changes": [vpc("prod", {}), subnet({"tags": object.union(good_tags("prod"), {"Owner": null})}), flow_log]}
}

test_tags_attribute_absent_denied if {
	count([m | some m in deny; startswith(m, "module.ivpc.aws_subnet.firewall[0] missing tag")]) == 6 with input as {"resource_changes": [vpc("prod", {}), rc_unknown(subnet_addr, "aws_subnet", {"map_public_ip_on_launch": false}, {}), flow_log]}
}

test_module_tag_unknown_allowed if {
	tags := object.remove(good_tags("prod"), ["Environment"])
	count([m | some m in deny; contains(m, "missing tag")]) == 0 with input as {"resource_changes": [vpc("prod", {}), rc_unknown(subnet_addr, "aws_subnet", {"map_public_ip_on_launch": false, "tags": tags}, {"tags": {"Environment": true}}), flow_log]}
}

test_caller_tag_unknown_still_denied if {
	tags := object.remove(good_tags("prod"), ["Project"])
	"module.ivpc.aws_subnet.firewall[0] missing tag Project" in deny with input as {"resource_changes": [vpc("prod", {}), rc_unknown(subnet_addr, "aws_subnet", {"map_public_ip_on_launch": false, "tags": tags}, {"tags": {"Project": true}}), flow_log]}
}

test_tags_map_unknown_denies_caller_tags_only if {
	msgs := {m | some m in deny; startswith(m, "module.ivpc.aws_subnet.firewall[0] missing tag")} with input as {"resource_changes": [vpc("prod", {}), rc_unknown(subnet_addr, "aws_subnet", {"map_public_ip_on_launch": false}, {"tags": true}), flow_log]}
	msgs == {
		"module.ivpc.aws_subnet.firewall[0] missing tag Project",
		"module.ivpc.aws_subnet.firewall[0] missing tag Owner",
		"module.ivpc.aws_subnet.firewall[0] missing tag CostCenter",
	}
}

# String booleans — AWS provider 6.x can write flags as strings in plan JSON
test_string_true_dns_support_allowed if {
	count(deny) == 0 with input as {"resource_changes": [vpc("prod", {"enable_dns_support": "true"}), subnet({}), attachment({}), nat, flow_log, alarm]}
}

test_string_false_dns_support_denied if {
	"module.ivpc.aws_vpc.this: enable_dns_support must be true" in deny with input as {"resource_changes": [vpc("prod", {"enable_dns_support": "false"}), flow_log]}
}

test_string_true_public_ip_denied if {
	"module.ivpc.aws_subnet.firewall[0]: subnets must not auto-assign public IPs" in deny with input as {"resource_changes": [vpc("prod", {}), subnet({"map_public_ip_on_launch": "true"}), flow_log]}
}

# Values known only at apply (plan JSON: absent from after, true in after_unknown)
test_dns_support_unknown_allowed if {
	count(deny) == 0 with input as {"resource_changes": [rc_unknown(vpc_addr, "aws_vpc", {"tags": good_tags("prod")}, {"enable_dns_support": true}), flow_log]}
}

test_dns_support_absent_not_unknown_denied if {
	"module.ivpc.aws_vpc.this: enable_dns_support must be true" in deny with input as {"resource_changes": [rc_unknown(vpc_addr, "aws_vpc", {"tags": good_tags("prod")}, {}), flow_log]}
}

test_public_ip_unknown_not_denied if {
	count([m | some m in deny; contains(m, "public IPs")]) == 0 with input as {"resource_changes": [vpc("prod", {}), rc_unknown(subnet_addr, "aws_subnet", {"tags": good_tags("prod")}, {"map_public_ip_on_launch": true}), flow_log]}
}

test_appliance_mode_unknown_allowed if {
	count(deny) == 0 with input as {"resource_changes": [vpc("prod", {}), rc_unknown(attachment_addr, "aws_ec2_transit_gateway_vpc_attachment", {"tags": good_tags("prod")}, {"appliance_mode_support": true}), flow_log]}
}

test_appliance_mode_absent_not_unknown_denied if {
	"module.ivpc.aws_ec2_transit_gateway_vpc_attachment.this: appliance_mode_support must be enable for inspection VPC attachments" in deny with input as {"resource_changes": [vpc("prod", {}), rc_unknown(attachment_addr, "aws_ec2_transit_gateway_vpc_attachment", {"tags": good_tags("prod")}, {}), flow_log]}
}
