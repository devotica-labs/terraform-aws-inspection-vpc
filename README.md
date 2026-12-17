# terraform-aws-inspection-vpc

> Devotica · Centralized Inspection VPC · Enterprise Pattern Module

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

A production-grade Terraform pattern module that builds the inspection VPC at the centre of a hub/spoke network and wires it to your Transit Gateway and AWS Network Firewall. Designed to be PCI-DSS and RBI-compliant out of the box — AZ-symmetric routing, appliance mode, private-only subnets and mandatory VPC flow logs are all built in. Clients choose the address space, the AZs and the egress model; the routing design is not negotiable.

---

## What this module does

- Creates an inspection VPC with three subnet tiers in every Availability Zone: Transit Gateway attachment subnets, Network Firewall subnets and NAT subnets.
- Attaches the VPC to your Transit Gateway with appliance mode on, and associates the attachment with the TGW's inspection route table.
- Routes every packet that arrives from the Transit Gateway to the firewall endpoint in the same AZ, and routes inspected traffic back to the Transit Gateway or out to the internet.
- Gives spokes inspected internet egress through one NAT Gateway per AZ, and sends the replies back through the firewall in the same AZ, so the firewall sees both directions of every flow.
- Records every flow in the VPC to your central S3 archive, and optionally to an encrypted CloudWatch log group.
- Raises CloudWatch alarms when a NAT Gateway runs out of ports or drops packets, if you give it an SNS topic.

---

## What you must decide (required inputs)

Some inputs have no default on purpose. They control the address space, the AZ layout and what the VPC connects to, and the right answer depends on your network, so the module makes you choose. If they are not set in a `.tfvars` file or the module block, Terraform prompts for them during `plan` and `apply`. Each variable's description lists the valid options, the trade-offs, any PCI-DSS or RBI requirement, and the Devotica recommendation in [brackets] — read it in the [Inputs](#inputs) table below before choosing.

| Variable | What it controls | Devotica recommendation |
|---|---|---|
| `name` | Name prefix for the VPC and every resource it creates | Region-scoped, e.g. `inspection-mumbai` |
| `vpc_cidr` | Address space of the inspection VPC (/24 or larger) | A `/23` from a dedicated range, e.g. `100.64.0.0/23` |
| `availability_zones` | AZs to deploy into (2 or 3) | 3 AZs matching the Transit Gateway and firewall |
| `transit_gateway_id` | The hub to attach to | `transit_gateway_id` output of terraform-aws-transit-gateway |
| `transit_gateway_route_table_id` | TGW route table the attachment is associated with | `route_table_ids["inspection"]` from the TGW module |
| `firewall_endpoint_ids_by_az` | Firewall endpoint per AZ for symmetric routing | `endpoint_ids_by_az` output of terraform-aws-network-firewall |
| `flow_logs_s3_bucket_arn` | Central archive for VPC flow logs | Log-archive account bucket with SSE-KMS |

`spoke_cidrs` is also required whenever NAT is enabled (the default): it is how return traffic finds its way back through the firewall to the Transit Gateway.

---

## What is always on (non-negotiable security baseline)

These settings are hardcoded and cannot be changed by passing variables.

| Setting | Value | Why |
|---|---|---|
| Appliance mode on the TGW attachment | `enable` | Keeps both directions of a flow in one AZ, so the firewall sees the whole flow |
| TGW default association / propagation | Disabled on the attachment | The attachment only joins the inspection route table you name |
| AZ-symmetric routing | TGW subnet → firewall endpoint in the same AZ; NAT subnet → firewall endpoint in the same AZ | Cross-AZ paths break stateful inspection |
| Private subnets | `map_public_ip_on_launch = false` on every subnet | Nothing in the inspection VPC gets a public IP except the NAT Gateways' Elastic IPs |
| Default security group | All rules removed | Nothing can use it by accident |
| VPC flow logs to S3 | Always on, `ALL` traffic, every field, Parquet with hourly partitions | There is no switch to turn them off |
| DNS support and hostnames | Enabled | Required for VPC endpoints and TGW DNS resolution |
| Module tags | `ManagedBy`, `Module`, `Environment` set last | Callers cannot override them |

---

## Optional features

| Feature | Variable | Default | Cost note |
|---|---|---|---|
| Inspected internet egress (IGW, NAT subnets, one NAT Gateway per AZ) | `enable_nat_gateway` | `true` | ~$0.045/hour per NAT Gateway plus $0.045/GB processed |
| CloudWatch flow logs (KMS-encrypted) | `flow_logs_cloudwatch_enabled`, `kms_key_arn` | `false` | CloudWatch ingestion and storage; flow logs are high volume |
| CloudWatch log retention | `flow_logs_cloudwatch_retention_days` | `365` | Storage cost grows with retention |
| NAT Gateway alarms (port allocation, packet drops — per AZ) | `alarm_sns_topic_arn` | off | Standard alarm charges |
| Subnet sizing per tier | `tgw_subnet_newbits`, `firewall_subnet_newbits`, `nat_subnet_newbits` | `4`, `4`, `3` | None |
| Extra TGW propagation | `tgw_propagation_route_table_ids` | `[]` | None — normally left empty |
| Flow log S3 prefix | `flow_logs_s3_prefix` | `vpc-flow-logs/` | None |

---

## Architecture

```
                       ┌──────────────────────── inspection VPC (one set per AZ) ──────────────────────┐
 spoke VPC ──► TGW ──► │ TGW subnet (AZ-x) ──0/0──► firewall endpoint (AZ-x) ──► firewall subnet (AZ-x) │
                ▲      │                                                            │          │        │
                │      │                                       spoke CIDRs ◄────────┘          │ 0/0    │
                └──────┼───────────────────────────────────────── to TGW                       ▼        │
                       │ NAT subnet (AZ-x): NAT Gateway ──0/0──► IGW ──► internet                       │
                       │ NAT subnet route: spoke CIDRs ──► firewall endpoint (AZ-x)  (return path)      │
                       └────────────────────────────────────────────────────────────────────────────────┘
```

**East-west (spoke to spoke):** spoke → TGW (spoke table: `0.0.0.0/0` → inspection attachment) → TGW subnet in AZ-x → firewall endpoint in AZ-x → firewall subnet → spoke CIDR → TGW (inspection table) → destination spoke.

**Egress (spoke to internet):** spoke → TGW → TGW subnet (AZ-x) → firewall endpoint (AZ-x) → firewall subnet: `0.0.0.0/0` → NAT Gateway (AZ-x) → NAT subnet: `0.0.0.0/0` → IGW → internet.

**Egress return:** internet → IGW → NAT Gateway (de-NAT to the spoke address) → NAT subnet: spoke CIDR → firewall endpoint (AZ-x) → firewall subnet: spoke CIDR → TGW → spoke.

The firewall sees the outbound half before NAT and the return half after de-NAT, both with the original spoke address, so its stateful engine matches them as one flow.

> **Why there is no IGW edge route table:** replies from the internet are addressed to the NAT Gateway, and the NAT subnet route above already sends them through the firewall after de-NAT. An edge route that sent the NAT subnet CIDR to the firewall would show it the reply half of a flow it never saw leave (internet → NAT private IP); under strict-order default-deny with stream exception `DROP`, the firewall drops it. Edge routing belongs to designs with public-facing workloads or NAT in front of the firewall, which this module does not build.

**Subnet plan.** Tiers are allocated sequentially and aligned with `cidrsubnets()`: all TGW subnets, then all firewall subnets, then all NAT subnets. With the defaults, a `/23` gives `/27` TGW and firewall subnets and `/26` NAT subnets; a `/24` gives `/28` and `/27`. NAT space is reserved even when NAT is off, so turning it on later does not renumber anything. The `subnet_cidrs_by_tier` output shows the plan.

---

## Usage

### Minimal example

```hcl
provider "aws" {
  region = "ap-south-1"
}

module "inspection_vpc" {
  source = "git::https://github.com/devotica-labs/terraform-aws-inspection-vpc.git?ref=v1.0.0"

  name               = "inspection-mumbai"
  vpc_cidr           = "100.64.0.0/23"                                   # dedicated, non-overlapping
  availability_zones = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

  transit_gateway_id             = "tgw-0a1b2c3d4e5f60718"               # TGW module output
  transit_gateway_route_table_id = "tgw-rtb-0a1b2c3d4e5f60711"           # route_table_ids["inspection"]

  firewall_endpoint_ids_by_az = {                                         # NFW module output
    "ap-south-1a" = "vpce-0a1b2c3d4e5f60711"
    "ap-south-1b" = "vpce-0a1b2c3d4e5f60722"
    "ap-south-1c" = "vpce-0a1b2c3d4e5f60733"
  }

  flow_logs_s3_bucket_arn = "arn:aws:s3:::devotica-log-archive-ap-south-1"
  spoke_cidrs             = ["10.0.0.0/8"]                                # required while NAT is on
}
```

### Production example (PCI-DSS / RBI) — composed with the firewall

```hcl
module "inspection_vpc" {
  source      = "git::https://github.com/devotica-labs/terraform-aws-inspection-vpc.git?ref=v1.0.0"
  name        = "inspection-mumbai"
  environment = "prod"

  vpc_cidr           = "100.64.0.0/23"
  availability_zones = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

  transit_gateway_id             = module.tgw.transit_gateway_id
  transit_gateway_route_table_id = module.tgw.route_table_ids["inspection"]
  firewall_endpoint_ids_by_az    = module.network_firewall.endpoint_ids_by_az

  spoke_cidrs = ["10.10.0.0/16", "10.20.0.0/16", "10.30.0.0/16"]

  flow_logs_s3_bucket_arn      = "arn:aws:s3:::devotica-log-archive-ap-south-1"
  flow_logs_cloudwatch_enabled = true
  kms_key_arn                  = aws_kms_key.vpc_logs.arn
  alarm_sns_topic_arn          = aws_sns_topic.network_alerts.arn

  tags = {
    Project    = "network-foundation"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "network-infra"
  }
}

module "network_firewall" {
  source = "git::https://github.com/devotica-labs/terraform-aws-network-firewall.git?ref=v2.0.0"
  name   = "inspection-mumbai"

  vpc_id     = module.inspection_vpc.vpc_id
  subnet_ids = module.inspection_vpc.firewall_subnet_ids

  home_net_cidrs = ["10.0.0.0/8"]
  # ...remaining firewall inputs
}
```

More examples: [`basic`](examples/basic), [`complete`](examples/complete) (every input) and [`ci`](examples/ci) (offline plan fixture for policy checks — not for deployment).

---

## Deployment guide

The three modules depend on each other in a specific way:

| Module | Needs from the others |
|---|---|
| terraform-aws-transit-gateway | nothing to create the hub; this module's `tgw_attachment_id` for spoke routes to the inspection VPC |
| terraform-aws-network-firewall | this module's `vpc_id` and `firewall_subnet_ids` |
| terraform-aws-inspection-vpc | the TGW ID and inspection route table; the firewall's `endpoint_ids_by_az` |

The firewall cannot be deployed before this module (it needs these subnets), and this module's routes need the firewall's endpoints. **Compose the firewall and this module in one root stack**, as in the production example. Terraform resolves dependencies per resource, not per module: subnets are created first, then the firewall, then the routes. A scratch composition of both modules plans with no dependency cycle.

Recommended order:

1. **Transit Gateway** (its own stack, or the same root): create the hub and its route tables (`inspection`, `prod`, `nonprod`, `shared`).
2. **Inspection VPC + Network Firewall** (one root): this module plus the firewall, wired as shown above.
3. **Back in the Transit Gateway stack**: register `tgw_attachment_id` as an external attachment and point spoke tables' `0.0.0.0/0` at it; propagate spoke attachments into the inspection table. Do **not** associate the attachment in the TGW module — this module already associates it with `transit_gateway_route_table_id`.
4. **Spoke VPCs**: send `0.0.0.0/0` (or the hub's ranges) to the Transit Gateway.

> **Transit Gateway module integration note:** terraform-aws-transit-gateway v2 only treats attachments in `vpc_attachments` with `inspection = true` as inspection targets for its default-route guardrail. An externally created attachment like this one is not marked, so spoke default routes to it are rejected unless you set `allow_uninspected_default_route = true`. The clean fix is an `inspection` flag on `external_attachments` in the TGW module; until then, document the override in the TGW stack.

---

## Before you deploy

- **Address space:** `vpc_cidr` must not overlap any spoke or on-premises range, and `spoke_cidrs` must not include `vpc_cidr`.
- **S3 archive:** the bucket policy must allow `delivery.logs.amazonaws.com` to write under the prefix, scoped with `aws:SourceAccount` and `aws:SourceArn`. With Hive partitions the objects land under `<prefix>AWSLogs/aws-account-id=<account>/…`.
- **KMS (CloudWatch logs only):** the key policy must allow `logs.<region>.amazonaws.com`, scoped with an `ArnLike` condition on `kms:EncryptionContext:aws:logs:arn`.
- **Shared TGW:** if the Transit Gateway is in another account, it must be shared to this account through RAM and the attachment accepted by the owner.
- **Cost:** NAT Gateways (per AZ, per hour and per GB), TGW attachment hours and data processing, and flow log delivery.

---

## Compliance

| Standard | Requirement | How this module satisfies it |
|---|---|---|
| PCI-DSS 1.3.1 | Restrict inbound traffic to the CDE | All spoke traffic enters through the firewall endpoint; the inspection VPC has no public subnets and a rule-less default security group |
| PCI-DSS 1.3.2 | Restrict outbound traffic from the CDE | Internet egress leaves only through the firewall and NAT, and replies return through the firewall |
| PCI-DSS 10.2.1 | Audit logs capture network activity | VPC flow logs to S3 are mandatory, log `ALL` traffic and include packet-level and path fields |
| PCI-DSS 10.5.1 | Retain audit logs for 12 months | The S3 archive lifecycle governs this; CloudWatch retention defaults to 365 days |
| RBI IT Framework | Network segmentation; no single point of failure | Dedicated inspection VPC between segments; per-AZ endpoints, NAT Gateways and route tables across 2–3 AZs |
| CERT-In Directions (Apr 2022) | Retain ICT logs for 180 days | S3 archive lifecycle; CloudWatch retention accepts 30–731 days, so choose ≥ 180 deliberately |

The OPA policies in [`policies/`](policies) run in this repository's CI against the offline `examples/ci` plan. To enforce them on a client deployment, run `conftest test --namespace inspection_vpc` with these policies against that deployment's `terraform show -json` output.

---

<!-- BEGIN_TF_DOCS -->
## Outputs

| Name | Description |
|------|-------------|
| <a name="output_alarm_arns"></a> [alarm\_arns](#output\_alarm\_arns) | Map of alarm name to ARN for all CloudWatch alarms created by this module. Empty map when alarm\_sns\_topic\_arn is not set or NAT is disabled. |
| <a name="output_firewall_route_table_ids_by_az"></a> [firewall\_route\_table\_ids\_by\_az](#output\_firewall\_route\_table\_ids\_by\_az) | Map of AZ name to firewall subnet route table ID. |
| <a name="output_firewall_subnet_ids"></a> [firewall\_subnet\_ids](#output\_firewall\_subnet\_ids) | List of Network Firewall subnet IDs, in the same order as availability\_zones. Pass to terraform-aws-network-firewall as subnet\_ids. |
| <a name="output_firewall_subnet_ids_by_az"></a> [firewall\_subnet\_ids\_by\_az](#output\_firewall\_subnet\_ids\_by\_az) | Map of AZ name to Network Firewall subnet ID. |
| <a name="output_flow_log_cloudwatch_id"></a> [flow\_log\_cloudwatch\_id](#output\_flow\_log\_cloudwatch\_id) | ID of the CloudWatch VPC flow log resource. Null when flow\_logs\_cloudwatch\_enabled is false. |
| <a name="output_flow_log_s3_id"></a> [flow\_log\_s3\_id](#output\_flow\_log\_s3\_id) | ID of the S3 VPC flow log resource. |
| <a name="output_internet_gateway_id"></a> [internet\_gateway\_id](#output\_internet\_gateway\_id) | ID of the Internet Gateway. Null when enable\_nat\_gateway = false. |
| <a name="output_nat_gateway_ids"></a> [nat\_gateway\_ids](#output\_nat\_gateway\_ids) | List of NAT Gateway IDs. Empty when enable\_nat\_gateway = false. |
| <a name="output_nat_gateway_ids_by_az"></a> [nat\_gateway\_ids\_by\_az](#output\_nat\_gateway\_ids\_by\_az) | Map of AZ name to NAT Gateway ID. Empty map when enable\_nat\_gateway = false. |
| <a name="output_nat_public_ips"></a> [nat\_public\_ips](#output\_nat\_public\_ips) | List of Elastic IP addresses assigned to NAT Gateways (the hub's egress IPs, for partner allow-lists). Empty when enable\_nat\_gateway = false. |
| <a name="output_nat_route_table_ids_by_az"></a> [nat\_route\_table\_ids\_by\_az](#output\_nat\_route\_table\_ids\_by\_az) | Map of AZ name to NAT subnet route table ID. Empty map when enable\_nat\_gateway = false. |
| <a name="output_nat_subnet_ids"></a> [nat\_subnet\_ids](#output\_nat\_subnet\_ids) | List of NAT Gateway subnet IDs, in the same order as availability\_zones. Empty when enable\_nat\_gateway = false. |
| <a name="output_subnet_cidrs_by_tier"></a> [subnet\_cidrs\_by\_tier](#output\_subnet\_cidrs\_by\_tier) | Planned subnet CIDRs per tier (tgw, firewall, nat), in availability\_zones order. NAT CIDRs are reserved even when NAT is disabled. |
| <a name="output_tgw_attachment_id"></a> [tgw\_attachment\_id](#output\_tgw\_attachment\_id) | ID of the Transit Gateway VPC attachment. Register it in terraform-aws-transit-gateway as an external attachment so spoke default routes can target it. |
| <a name="output_tgw_route_table_ids_by_az"></a> [tgw\_route\_table\_ids\_by\_az](#output\_tgw\_route\_table\_ids\_by\_az) | Map of AZ name to TGW attachment subnet route table ID. |
| <a name="output_tgw_subnet_ids"></a> [tgw\_subnet\_ids](#output\_tgw\_subnet\_ids) | List of TGW attachment subnet IDs, in the same order as availability\_zones. |
| <a name="output_tgw_subnet_ids_by_az"></a> [tgw\_subnet\_ids\_by\_az](#output\_tgw\_subnet\_ids\_by\_az) | Map of AZ name to TGW attachment subnet ID. |
| <a name="output_vpc_cidr"></a> [vpc\_cidr](#output\_vpc\_cidr) | CIDR block of the inspection VPC. |
| <a name="output_vpc_id"></a> [vpc\_id](#output\_vpc\_id) | ID of the inspection VPC. |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_availability_zones"></a> [availability\_zones](#input\_availability\_zones) | List of Availability Zone names to deploy into. One subnet per tier per AZ.<br/>Must match the AZs used by the Transit Gateway attachment and the Network Firewall.<br/><br/>Options:<br/>  2 AZs — Development and cost-sensitive non-production only.<br/>           Warning: a single AZ failure halves inspection capacity, and spokes in<br/>           the lost AZ depend on cross-AZ failover.<br/>  3 AZs — [Devotica recommendation for all production workloads]<br/>           Expected for PCI-DSS and RBI resilience reviews.<br/><br/>Example: ["ap-south-1a", "ap-south-1b", "ap-south-1c"]<br/><br/>[Devotica recommendation: 3 AZs matching the Transit Gateway]<br/>RBI IT Framework: Critical infrastructure must have no single point of failure.<br/>Cost: NAT Gateways and firewall endpoints are billed per AZ. | `list(string)` | n/a | yes |
| <a name="input_firewall_endpoint_ids_by_az"></a> [firewall\_endpoint\_ids\_by\_az](#input\_firewall\_endpoint\_ids\_by\_az) | Map of Availability Zone name to Network Firewall endpoint ID.<br/>Pass the endpoint\_ids\_by\_az output from terraform-aws-network-firewall.<br/><br/>This is used to build AZ-symmetric route tables. Traffic from TGW attachment<br/>subnets in AZ-a must go to the firewall endpoint in AZ-a — mixing AZs breaks<br/>appliance mode and causes asymmetric routing, which the firewall drops.<br/><br/>Example:<br/>  {<br/>    "ap-south-1a" = "vpce-0a1b2c3d4e5f60711"<br/>    "ap-south-1b" = "vpce-0a1b2c3d4e5f60722"<br/>    "ap-south-1c" = "vpce-0a1b2c3d4e5f60733"<br/>  }<br/><br/>The firewall is deployed into this module's firewall\_subnet\_ids, so compose both<br/>modules in one root: this module's subnets feed the firewall, and the firewall's<br/>endpoints feed this module's routes (Terraform resolves this per resource, not per module).<br/><br/>[Devotica recommendation: always use endpoint\_ids\_by\_az from the NFW module output]<br/>CRITICAL: Every AZ in availability\_zones must have an entry in this map. | `map(string)` | n/a | yes |
| <a name="input_flow_logs_s3_bucket_arn"></a> [flow\_logs\_s3\_bucket\_arn](#input\_flow\_logs\_s3\_bucket\_arn) | ARN of the S3 bucket in the central log-archive account for VPC flow logs.<br/>Required — flow logs cannot be disabled.<br/><br/>The bucket must have:<br/>- SSE-KMS encryption with a CMK<br/>- A bucket policy allowing delivery.logs.amazonaws.com with aws:SourceAccount<br/>  and aws:SourceArn conditions<br/><br/>[Devotica recommendation: use the central log-archive account bucket]<br/>PCI-DSS 10.2.1: Network traffic logs required for in-scope systems.<br/>PCI-DSS 10.5.1: Log retention minimum 12 months (set on the bucket lifecycle).<br/>CERT-In Directions (Apr 2022): Minimum 180 days for ICT infrastructure logs.<br/>Cost: S3 delivery is billed per GB of flow logs ingested. | `string` | n/a | yes |
| <a name="input_name"></a> [name](#input\_name) | Base name for the inspection VPC and all resources it creates.<br/>Used as a prefix. Must be lowercase alphanumeric and hyphens only.<br/>Example: "inspection-mumbai" or "hub-prod"<br/><br/>[Devotica recommendation: include the region in the name for multi-region deployments] | `string` | n/a | yes |
| <a name="input_transit_gateway_id"></a> [transit\_gateway\_id](#input\_transit\_gateway\_id) | ID of the Transit Gateway to attach this inspection VPC to.<br/>Pass the transit\_gateway\_id output from terraform-aws-transit-gateway.<br/><br/>The TGW must already exist and be shared with this account (or in the same account).<br/>The module creates the VPC attachment with appliance mode enabled automatically.<br/><br/>[Devotica recommendation: deploy terraform-aws-transit-gateway first, then reference its output] | `string` | n/a | yes |
| <a name="input_transit_gateway_route_table_id"></a> [transit\_gateway\_route\_table\_id](#input\_transit\_gateway\_route\_table\_id) | ID of the TGW route table to associate this inspection VPC attachment with.<br/>This is the "inspection" route table on the Transit Gateway — the one that<br/>holds routes back to spoke VPCs after traffic passes the firewall.<br/><br/>Pass the route\_table\_ids["inspection"] output from terraform-aws-transit-gateway.<br/>Do NOT also associate this attachment in the TGW module (an attachment can have<br/>only one association).<br/><br/>[Devotica recommendation: use a dedicated inspection route table, not the default] | `string` | n/a | yes |
| <a name="input_vpc_cidr"></a> [vpc\_cidr](#input\_vpc\_cidr) | CIDR block for the inspection VPC.<br/><br/>Rules:<br/>- Must be private RFC-1918 space (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16)<br/>  or shared address space (100.64.0.0/10).<br/>- Must NOT overlap with any spoke VPC CIDR or on-premises range.<br/>- /24 or larger. Subnets are carved sequentially per tier (TGW, firewall, NAT),<br/>  so the default newbits fit 3 AZs in a /24.<br/>- This CIDR is used only for the inspection VPC infrastructure; workload traffic<br/>  passes THROUGH this VPC, not from it.<br/><br/>Options:<br/>  /24 — 256 addresses. Tight but sufficient for 3 AZs with /28 TGW and firewall subnets.<br/>  /23 — 512 addresses. [Devotica recommendation] Comfortable headroom.<br/>  /22 — 1024 addresses. Use when adding future subnet tiers.<br/><br/>[Devotica recommendation: a /23 from a dedicated inspection range, e.g. 100.64.0.0/23]<br/>PCI-DSS 1.3.1: Inspection VPC must be isolated from workload VPCs. | `string` | n/a | yes |
| <a name="input_alarm_sns_topic_arn"></a> [alarm\_sns\_topic\_arn](#input\_alarm\_sns\_topic\_arn) | SNS topic ARN for CloudWatch alarm notifications.<br/>When set (and enable\_nat\_gateway = true), the module creates per-AZ alarms for:<br/>- NAT Gateway ErrorPortAllocation (source-port exhaustion)<br/>- NAT Gateway PacketsDropCount (packets dropped by the NAT Gateway)<br/><br/>[Devotica recommendation: always set for production]<br/>PCI-DSS 10.4.1.1: Automated mechanisms to review logs and security events.<br/>Cost: Standard CloudWatch alarm charges (two alarms per AZ). | `string` | `null` | no |
| <a name="input_enable_nat_gateway"></a> [enable\_nat\_gateway](#input\_enable\_nat\_gateway) | Create an Internet Gateway, NAT subnets and one NAT Gateway per Availability Zone<br/>for inspected outbound internet access. Required when spoke VPCs send internet<br/>egress through this inspection VPC. When true, spoke\_cidrs must be set so return<br/>traffic can be routed back through the firewall to the Transit Gateway.<br/><br/>[Devotica recommendation: true for production hubs with egress traffic]<br/>Cost: Each NAT Gateway costs approximately $0.045/hour plus $0.045/GB processed.<br/>      With 3 AZs, that is 3 NAT Gateways. Disable only for east-west-only hubs<br/>      with no internet egress path. | `bool` | `true` | no |
| <a name="input_environment"></a> [environment](#input\_environment) | Deployment environment. Used in resource naming, tags, and OPA policy evaluation.<br/><br/>Options:<br/>  "prod"    — Production. Full compliance checks enforced. [Devotica default]<br/>  "staging" — Pre-production. Compliance checks enforced.<br/>  "dev"     — Development. Relaxed defaults.<br/>  "sandbox" — Ephemeral. Minimal cost configuration. | `string` | `"prod"` | no |
| <a name="input_firewall_subnet_newbits"></a> [firewall\_subnet\_newbits](#input\_firewall\_subnet\_newbits) | Number of bits to add to vpc\_cidr for Network Firewall subnets.<br/>The result must be /28 or larger (AWS minimum for firewall subnets).<br/><br/>[Devotica recommendation: 4] | `number` | `4` | no |
| <a name="input_flow_logs_cloudwatch_enabled"></a> [flow\_logs\_cloudwatch\_enabled](#input\_flow\_logs\_cloudwatch\_enabled) | Enable VPC flow log delivery to CloudWatch in addition to S3.<br/>S3 delivery is always on. CloudWatch adds a live-query destination.<br/><br/>[Devotica recommendation: true for production — enables real-time flow analysis]<br/>Cost: CloudWatch ingestion and storage charges apply. VPC flow logs are<br/>      high volume. S3 alone is sufficient for compliance archival.<br/>Requires kms\_key\_arn to be set. | `bool` | `false` | no |
| <a name="input_flow_logs_cloudwatch_retention_days"></a> [flow\_logs\_cloudwatch\_retention\_days](#input\_flow\_logs\_cloudwatch\_retention\_days) | Retention in days for the CloudWatch flow log group.<br/>Only used when flow\_logs\_cloudwatch\_enabled = true.<br/><br/>[Devotica recommendation: 365 days (PCI-DSS 10.5.1 minimum)]<br/>Valid values: 30, 60, 90, 180, 365, 731.<br/>CERT-In Directions (Apr 2022): Minimum 180 days. | `number` | `365` | no |
| <a name="input_flow_logs_s3_prefix"></a> [flow\_logs\_s3\_prefix](#input\_flow\_logs\_s3\_prefix) | S3 key prefix for VPC flow log objects. Must not start with '/' or 'AWSLogs' (reserved). Default: vpc-flow-logs/ | `string` | `"vpc-flow-logs/"` | no |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of a customer-managed KMS key for encrypting the CloudWatch flow log group.<br/>Required when flow\_logs\_cloudwatch\_enabled = true. Must be in the same region,<br/>and its key policy must allow logs.<region>.amazonaws.com.<br/><br/>[Devotica recommendation: a dedicated VPC logging key with rotation enabled]<br/>PCI-DSS 3.5: Strong cryptography required for stored audit data. | `string` | `null` | no |
| <a name="input_nat_subnet_newbits"></a> [nat\_subnet\_newbits](#input\_nat\_subnet\_newbits) | Number of bits to add to vpc\_cidr for NAT Gateway subnets.<br/>These carry NAT Gateway ENIs only — no workloads.<br/><br/>[Devotica recommendation: 3 (gives /26 from a /23 VPC)] | `number` | `3` | no |
| <a name="input_spoke_cidrs"></a> [spoke\_cidrs](#input\_spoke\_cidrs) | List of spoke VPC CIDRs (and on-premises ranges) that this inspection VPC routes for.<br/>Used for two sets of routes:<br/>  - firewall subnet route tables: spoke CIDR → Transit Gateway (after inspection);<br/>  - NAT subnet route tables: spoke CIDR → firewall endpoint in the same AZ, so<br/>    internet return traffic is inspected on the way back after de-NAT.<br/><br/>Required when enable\_nat\_gateway = true. If empty with NAT disabled, firewall<br/>subnets get a single 0.0.0.0/0 → Transit Gateway route instead.<br/><br/>Example: ["10.1.0.0/16", "10.2.0.0/16", "10.3.0.0/16"]<br/>A summary such as ["10.0.0.0/8"] works if it does not include vpc\_cidr.<br/><br/>[Devotica recommendation: list all spoke VPC CIDRs explicitly for auditability] | `list(string)` | `[]` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags for all taggable resources. Supply Project, Owner, CostCenter and Repo. ManagedBy, Module and Environment are set by the module and cannot be overridden. | `map(string)` | `{}` | no |
| <a name="input_tgw_propagation_route_table_ids"></a> [tgw\_propagation\_route\_table\_ids](#input\_tgw\_propagation\_route\_table\_ids) | List of TGW route table IDs to propagate this attachment's CIDR into.<br/>Usually empty for an inspection VPC — spokes route to the TGW, not to this VPC<br/>directly. Leave empty unless your design requires explicit propagation.<br/>IDs must be known at plan time (they are for\_each keys).<br/><br/>[Devotica recommendation: leave empty for standard inspection VPC designs] | `list(string)` | `[]` | no |
| <a name="input_tgw_subnet_newbits"></a> [tgw\_subnet\_newbits](#input\_tgw\_subnet\_newbits) | Number of bits to add to vpc\_cidr for TGW attachment subnets.<br/>The result must be /28 or larger (AWS minimum for TGW attachment subnets).<br/><br/>With a /23 VPC CIDR and newbits=4: subnets are /27 (32 addresses each).<br/>With a /24 VPC CIDR and newbits=4: subnets are /28 (16 addresses each).<br/><br/>[Devotica recommendation: 4]<br/>Cost: No impact. TGW attachment subnets carry only TGW ENIs. | `number` | `4` | no |
<!-- END_TF_DOCS -->

---

## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.11.0 |
| aws | >= 6.44, < 7.0 |

---

## Resources created

**VPC**
- `aws_vpc.this` — DNS support and hostnames on
- `aws_default_security_group.this` — all rules removed

**TGW attachment tier** (one per AZ unless noted)
- `aws_subnet.tgw`, `aws_route_table.tgw`, `aws_route_table_association.tgw`
- `aws_route.tgw_to_firewall` — `0.0.0.0/0` → firewall endpoint in the same AZ
- `aws_ec2_transit_gateway_vpc_attachment.this` — appliance mode on (one)
- `aws_ec2_transit_gateway_route_table_association.this` — inspection route table (one)
- `aws_ec2_transit_gateway_route_table_propagation.this` — only for `tgw_propagation_route_table_ids`

**Firewall tier** (one per AZ)
- `aws_subnet.firewall`, `aws_route_table.firewall`, `aws_route_table_association.firewall`
- `aws_route.firewall_spoke_to_tgw` — each spoke CIDR → TGW
- `aws_route.firewall_to_nat` — `0.0.0.0/0` → NAT Gateway in the same AZ (when NAT is on)
- `aws_route.firewall_default_to_tgw` — `0.0.0.0/0` → TGW (only when NAT is off and `spoke_cidrs` is empty)

**NAT tier** (when `enable_nat_gateway = true`)
- `aws_internet_gateway.this` (one)
- `aws_subnet.nat`, `aws_eip.nat`, `aws_nat_gateway.this`, `aws_route_table.nat`, `aws_route_table_association.nat` (one per AZ)
- `aws_route.nat_to_igw` — `0.0.0.0/0` → IGW
- `aws_route.nat_spoke_to_firewall` — each spoke CIDR → firewall endpoint in the same AZ (return path)

**Flow logs**
- `aws_flow_log.s3` — always
- `aws_cloudwatch_log_group.flow_logs`, `aws_iam_role.flow_logs`, `aws_iam_role_policy.flow_logs`, `aws_flow_log.cloudwatch` — when `flow_logs_cloudwatch_enabled = true`

**Alarms** (when `alarm_sns_topic_arn` is set and NAT is on; one per AZ)
- `aws_cloudwatch_metric_alarm.nat_error_port_allocation`
- `aws_cloudwatch_metric_alarm.nat_connection_error` (PacketsDropCount)

---

## Support

This module is maintained by Devotica / V3 Consultancies. For issues or questions, open a GitHub issue or contact the platform team.
