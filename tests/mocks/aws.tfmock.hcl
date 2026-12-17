# Shared mock values for unit and contract tests. No AWS calls are made.

mock_data "aws_caller_identity" {
  defaults = { account_id = "111122223333", arn = "arn:aws:iam::111122223333:role/devotica-ci" }
}

mock_data "aws_region" {
  defaults = { region = "ap-south-1", name = "ap-south-1" }
}

mock_data "aws_partition" {
  defaults = { partition = "aws" }
}

mock_resource "aws_vpc" {
  defaults = { id = "vpc-0123456789abcdef0", arn = "arn:aws:ec2:ap-south-1:111122223333:vpc/vpc-0123456789abcdef0" }
}

mock_resource "aws_subnet" {
  defaults = { id = "subnet-0123456789abcdef0" }
}

mock_resource "aws_internet_gateway" {
  defaults = { id = "igw-0123456789abcdef0" }
}

mock_resource "aws_eip" {
  defaults = { id = "eipalloc-0123456789abcdef0", public_ip = "203.0.113.10" }
}

mock_resource "aws_nat_gateway" {
  defaults = { id = "nat-0123456789abcdef0" }
}

mock_resource "aws_ec2_transit_gateway_vpc_attachment" {
  defaults = { id = "tgw-attach-0123456789abcdef0" }
}

mock_resource "aws_ec2_transit_gateway_route_table_association" {
  defaults = { id = "tgw-rtb-0123456789abcdef0_tgw-attach-0123456789abcdef0" }
}

mock_resource "aws_route_table" {
  defaults = { id = "rtb-0123456789abcdef0" }
}

mock_resource "aws_route" {
  defaults = { id = "r-rtb-0123456789abcdef0" }
}

mock_resource "aws_route_table_association" {
  defaults = { id = "rtbassoc-0123456789abcdef0" }
}

mock_resource "aws_flow_log" {
  defaults = { id = "fl-0123456789abcdef0" }
}

mock_resource "aws_cloudwatch_log_group" {
  defaults = { arn = "arn:aws:logs:ap-south-1:111122223333:log-group:/aws/vpc/flow-logs/ivpc-test" }
}

mock_resource "aws_iam_role" {
  defaults = { arn = "arn:aws:iam::111122223333:role/ivpc-test-vpc-flow-logs" }
}

mock_resource "aws_cloudwatch_metric_alarm" {
  defaults = { arn = "arn:aws:cloudwatch:ap-south-1:111122223333:alarm:ivpc-test-nat" }
}
