# NAT Gateway alarms, one set per AZ (AWS/NATGateway metrics are per NAT Gateway).
#
# There is no VPC flow log delivery-error alarm: AWS does not publish a CloudWatch
# metric for flow log delivery failures (AWS/Logs DeliveryErrors covers subscription
# filters only). Delivery health is reported in the flow log's deliver-logs-status.

locals {
  nat_alarm_azs = local.alarms_enabled && var.enable_nat_gateway ? toset(var.availability_zones) : toset([])
}

resource "aws_cloudwatch_metric_alarm" "nat_error_port_allocation" {
  for_each = local.nat_alarm_azs

  alarm_name          = "${var.name}-nat-error-port-allocation-${each.key}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ErrorPortAllocation"
  namespace           = "AWS/NATGateway"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "NAT Gateway in ${each.key} is failing to allocate ports — indicates SNAT exhaustion. Scale workloads or add another NAT Gateway."
  alarm_actions       = [var.alarm_sns_topic_arn]
  ok_actions          = [var.alarm_sns_topic_arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    NatGatewayId = local.nat_gateway_ids_by_az[each.key]
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "nat_connection_error" {
  for_each = local.nat_alarm_azs

  alarm_name          = "${var.name}-nat-packets-drop-${each.key}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "PacketsDropCount"
  namespace           = "AWS/NATGateway"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "NAT Gateway in ${each.key} is dropping packets — may indicate routing issues or NAT Gateway errors."
  alarm_actions       = [var.alarm_sns_topic_arn]
  ok_actions          = [var.alarm_sns_topic_arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    NatGatewayId = local.nat_gateway_ids_by_az[each.key]
  }

  tags = local.common_tags
}
