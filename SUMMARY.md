# terraform-aws-inspection-vpc — Design Summary (v1.0.0)

This document explains what the module does, why each design decision was made, what a client gets, and what still needs a live AWS run. It is written for a lead architect or technical reviewer.

---

## What the module does

It builds the inspection VPC at the centre of a hub/spoke network and wires it between the Transit Gateway (terraform-aws-transit-gateway) and AWS Network Firewall (terraform-aws-network-firewall). Every packet between spokes, and between spokes and the internet, crosses the firewall endpoint in the same Availability Zone it arrived in — in both directions.

## What the client gets

- A VPC with three subnet tiers per AZ (TGW attachment, firewall, NAT), sized automatically from one CIDR.
- A TGW attachment with appliance mode on, associated with the TGW's inspection route table.
- Per-AZ route tables that keep every flow in one AZ, including the internet return path.
- Optional inspected internet egress: IGW and one NAT Gateway per AZ.
- Mandatory VPC flow logs to S3 (every field, Parquet, hourly partitions) and optional KMS-encrypted CloudWatch logs.
- NAT Gateway alarms, OPA policies, offline CI fixture, mock test suite and documentation.

---

## Design decisions

### AZ-symmetric routing, enforced in the route tables
Each AZ has its own TGW-subnet route table whose only route sends `0.0.0.0/0` to that AZ's firewall endpoint, and its own NAT-subnet route table that sends spoke CIDRs to the same endpoint. The TGW attachment's appliance mode keeps flows in one AZ on the TGW side; these routes keep them in one AZ inside the VPC. A missing AZ in `firewall_endpoint_ids_by_az` fails the plan.

### Egress return path through the NAT subnet, not the IGW edge
Traffic leaves through the firewall before NAT, so replies must reach the firewall after de-NAT. The NAT subnet route table sends spoke CIDRs to the firewall endpoint in the same AZ, so the firewall sees both halves of every flow with the original spoke address.

The original specification also called for an IGW edge (ingress) route table sending the NAT subnet CIDR to the firewall. That route was deliberately **not** built: it would show the firewall the reply half of a flow it never saw leave (internet → NAT private IP). Under the firewall module's strict-order default-deny with stream exception `DROP`, those replies would be dropped and egress would fail. Edge routing is for designs with public-facing workloads or NAT in front of the firewall (which would also hide spoke addresses from the firewall's rules and logs).

### Spoke CIDRs are required when NAT is on
With NAT enabled, the firewall subnets' default route points at the NAT Gateway. Without explicit spoke routes there would be no path back to the Transit Gateway, and every return packet to a spoke would be lost. A plan-time check makes `spoke_cidrs` mandatory in that case. Explicit spoke CIDRs are also more auditable than a broad summary.

### Sequential, aligned subnet allocation
Subnets are carved with `cidrsubnets()` — all TGW subnets, then all firewall subnets, then all NAT subnets — so tiers with different sizes never overlap. (Fixed per-tier indexes with mixed sizes would overlap, and the third NAT subnet would fall outside a /23.) Plan-time checks reject a plan that does not fit or any subnet smaller than /28. NAT space is reserved even when NAT is off, so enabling it later renumbers nothing. With defaults, a /24 fits three AZs.

### One root stack with the firewall
The firewall module needs this module's `firewall_subnet_ids`; this module needs the firewall's `endpoint_ids_by_az`. They cannot be applied as separate, ordered stacks, so the README recommends composing both in one root. Terraform resolves dependencies per resource (subnets → firewall → routes); a scratch composition of both modules planned 59 resources with no cycle. For the same reason the endpoint check lives on the routes, not on the VPC — a precondition on `aws_vpc` that read the endpoint map would itself create a cycle.

### NAT tier is all-or-nothing
When `enable_nat_gateway = false`, no IGW, NAT subnets, EIPs or NAT route tables are created: an IGW with nothing behind it is surface area with no purpose. East-west-only hubs then send inspected traffic back to the TGW (explicit spoke routes, or `0.0.0.0/0` when no spokes are listed).

### Flow logs that cannot be turned off
S3 delivery is always created with `traffic_type = ALL`, every VPC flow log field through version 5 (including packet-level addresses and traffic path), 60-second aggregation and Parquet with hourly Hive partitions for cheap Athena queries. The optional CloudWatch copy requires a customer-managed key; its delivery role trusts only `vpc-flow-logs.amazonaws.com` from this account (`aws:SourceAccount` and `aws:SourceArn`).

### Offline-plannable by design
The module reads no infrastructure: `aws_region` and `aws_partition` resolve locally, and `aws_caller_identity` is read only when the CloudWatch role is created. That keeps `examples/ci` plannable with placeholder credentials for the shared conftest job and the module policy gate.

### Default security group locked down
The VPC's default security group is adopted with no ingress or egress rules, so nothing can be launched into a permissive group by accident (Checkov CKV2_AWS_12).

### No flow-log delivery alarm
The specification asked for a `DeliveryErrors` alarm. AWS does not publish a CloudWatch metric for VPC flow log delivery failures (`AWS/Logs DeliveryErrors` covers subscription filters), so such an alarm would never fire; it was omitted. Delivery health is visible in the flow log's `deliver-logs-status`.

---

## Integration with the other modules

| Module | Wiring |
|---|---|
| terraform-aws-network-firewall | `vpc_id = module.inspection_vpc.vpc_id`, `subnet_ids = module.inspection_vpc.firewall_subnet_ids`; feed `endpoint_ids_by_az` back. Set `home_net_cidrs` to the spoke supernet. |
| terraform-aws-transit-gateway | Pass `transit_gateway_id` and `route_table_ids["inspection"]` in. Register `tgw_attachment_id` as an external attachment for spoke default routes; do not associate it again. |

**Known gap in the TGW module:** its default-route guardrail only recognises `vpc_attachments` with `inspection = true`. This attachment is external, so spoke default routes to it need `allow_uninspected_default_route = true` until the TGW module gains an `inspection` flag on `external_attachments`. Recommended follow-up for terraform-aws-transit-gateway.

---

## Verification

| Check | Result |
|---|---|
| `terraform validate` (module and all three examples) | Passed |
| `terraform test` (mock provider) | 26/26 passed: 25 unit runs (12 positive, 13 rejection) and 1 contract run |
| Subnet maths | /23 → `/27` TGW and firewall, `/26` NAT, no overlap; /24 → `/28` and `/27` |
| Offline plan of `examples/ci` | 60 resources, no AWS calls; every field the Rego rules read is present and compliant |
| Composition with terraform-aws-network-firewall | Planned 59 resources with no dependency cycle (tested against the v1 firewall module, the copy available) |
| `conftest verify` (Rego tests) | Not run locally; runs in CI via `policy.yml` |

---

## What still needs a live AWS run

- End-to-end traffic: spoke → spoke and spoke → internet → spoke through the firewall in each AZ, with the firewall's ALERT/FLOW logs showing one flow per connection.
- An AZ-failure drill: confirm appliance mode and per-AZ routes keep flows symmetric when an AZ's endpoint is lost.
- S3 flow log delivery to the central bucket with its existing policy and KMS key; CloudWatch delivery through the module role.
- NAT Gateway alarm behaviour (`ErrorPortAllocation`, `PacketsDropCount`) under load.
- Cross-account TGW: attachment acceptance by the TGW owner when the TGW is shared through RAM.
- The composed stack with terraform-aws-network-firewall v2 (the copy tested here was v1).

---

## Open items

- **LICENSE:** carries the portfolio's short Apache-2.0 header with a placeholder; replace it with the full Apache-2.0 text before publishing to the Terraform Registry.
- **TGW module follow-up:** add `inspection` to `external_attachments` so the guardrail recognises this attachment.
- **No integration test suite yet:** a sandbox suite (VPC + firewall + TGW) should live in `tests/integration/` so a plain `terraform test` never creates resources.

---

*Generated by Devotica automated module build — 2026-12-02*
