################################################################################
# GROUP A — Required variables (no default; Terraform prompts if unset)
################################################################################

variable "name" {
  type        = string
  description = <<-EOT
    Base name for the inspection VPC and all resources it creates.
    Used as a prefix. Must be lowercase alphanumeric and hyphens only.
    Example: "inspection-mumbai" or "hub-prod"

    [Devotica recommendation: include the region in the name for multi-region deployments]
  EOT
  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.name)) && length(var.name) >= 3 && length(var.name) <= 40
    error_message = "name must be 3-40 lowercase alphanumeric characters and hyphens."
  }
}

variable "vpc_cidr" {
  type        = string
  description = <<-EOT
    CIDR block for the inspection VPC.

    Rules:
    - Must be private RFC-1918 space (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16)
      or shared address space (100.64.0.0/10).
    - Must NOT overlap with any spoke VPC CIDR or on-premises range.
    - /24 or larger. Subnets are carved sequentially per tier (TGW, firewall, NAT),
      so the default newbits fit 3 AZs in a /24.
    - This CIDR is used only for the inspection VPC infrastructure; workload traffic
      passes THROUGH this VPC, not from it.

    Options:
      /24 — 256 addresses. Tight but sufficient for 3 AZs with /28 TGW and firewall subnets.
      /23 — 512 addresses. [Devotica recommendation] Comfortable headroom.
      /22 — 1024 addresses. Use when adding future subnet tiers.

    [Devotica recommendation: a /23 from a dedicated inspection range, e.g. 100.64.0.0/23]
    PCI-DSS 1.3.1: Inspection VPC must be isolated from workload VPCs.
  EOT
  validation {
    condition = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) <= 24 && can(regex(
      "^(10\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.|192\\.168\\.|100\\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\\.)",
      var.vpc_cidr
    ))
    error_message = "vpc_cidr must be a /24 or larger block in RFC-1918 space or 100.64.0.0/10."
  }
}

variable "availability_zones" {
  type        = list(string)
  description = <<-EOT
    List of Availability Zone names to deploy into. One subnet per tier per AZ.
    Must match the AZs used by the Transit Gateway attachment and the Network Firewall.

    Options:
      2 AZs — Development and cost-sensitive non-production only.
               Warning: a single AZ failure halves inspection capacity, and spokes in
               the lost AZ depend on cross-AZ failover.
      3 AZs — [Devotica recommendation for all production workloads]
               Expected for PCI-DSS and RBI resilience reviews.

    Example: ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

    [Devotica recommendation: 3 AZs matching the Transit Gateway]
    RBI IT Framework: Critical infrastructure must have no single point of failure.
    Cost: NAT Gateways and firewall endpoints are billed per AZ.
  EOT
  validation {
    condition     = length(var.availability_zones) >= 2 && length(var.availability_zones) <= 3 && length(distinct(var.availability_zones)) == length(var.availability_zones)
    error_message = "availability_zones must contain 2 or 3 unique AZ names."
  }
}

variable "transit_gateway_id" {
  type        = string
  description = <<-EOT
    ID of the Transit Gateway to attach this inspection VPC to.
    Pass the transit_gateway_id output from terraform-aws-transit-gateway.

    The TGW must already exist and be shared with this account (or in the same account).
    The module creates the VPC attachment with appliance mode enabled automatically.

    [Devotica recommendation: deploy terraform-aws-transit-gateway first, then reference its output]
  EOT
  validation {
    condition     = can(regex("^tgw-[0-9a-f]{8,17}$", var.transit_gateway_id))
    error_message = "transit_gateway_id must be a valid TGW ID (tgw-xxxxxxxxxxxxxxxxx)."
  }
}

variable "transit_gateway_route_table_id" {
  type        = string
  description = <<-EOT
    ID of the TGW route table to associate this inspection VPC attachment with.
    This is the "inspection" route table on the Transit Gateway — the one that
    holds routes back to spoke VPCs after traffic passes the firewall.

    Pass the route_table_ids["inspection"] output from terraform-aws-transit-gateway.
    Do NOT also associate this attachment in the TGW module (an attachment can have
    only one association).

    [Devotica recommendation: use a dedicated inspection route table, not the default]
  EOT
  validation {
    condition     = can(regex("^tgw-rtb-[0-9a-f]{8,17}$", var.transit_gateway_route_table_id))
    error_message = "transit_gateway_route_table_id must be a valid TGW route table ID (tgw-rtb-xxxxxxxxxxxxxxxxx)."
  }
}

variable "firewall_endpoint_ids_by_az" {
  type        = map(string)
  description = <<-EOT
    Map of Availability Zone name to Network Firewall endpoint ID.
    Pass the endpoint_ids_by_az output from terraform-aws-network-firewall.

    This is used to build AZ-symmetric route tables. Traffic from TGW attachment
    subnets in AZ-a must go to the firewall endpoint in AZ-a — mixing AZs breaks
    appliance mode and causes asymmetric routing, which the firewall drops.

    Example:
      {
        "ap-south-1a" = "vpce-0a1b2c3d4e5f60711"
        "ap-south-1b" = "vpce-0a1b2c3d4e5f60722"
        "ap-south-1c" = "vpce-0a1b2c3d4e5f60733"
      }

    The firewall is deployed into this module's firewall_subnet_ids, so compose both
    modules in one root: this module's subnets feed the firewall, and the firewall's
    endpoints feed this module's routes (Terraform resolves this per resource, not per module).

    [Devotica recommendation: always use endpoint_ids_by_az from the NFW module output]
    CRITICAL: Every AZ in availability_zones must have an entry in this map.
  EOT
}

variable "flow_logs_s3_bucket_arn" {
  type        = string
  description = <<-EOT
    ARN of the S3 bucket in the central log-archive account for VPC flow logs.
    Required — flow logs cannot be disabled.

    The bucket must have:
    - SSE-KMS encryption with a CMK
    - A bucket policy allowing delivery.logs.amazonaws.com with aws:SourceAccount
      and aws:SourceArn conditions

    [Devotica recommendation: use the central log-archive account bucket]
    PCI-DSS 10.2.1: Network traffic logs required for in-scope systems.
    PCI-DSS 10.5.1: Log retention minimum 12 months (set on the bucket lifecycle).
    CERT-In Directions (Apr 2022): Minimum 180 days for ICT infrastructure logs.
    Cost: S3 delivery is billed per GB of flow logs ingested.
  EOT
  validation {
    condition     = can(regex("^arn:aws[a-z-]*:s3:::[a-z0-9][a-z0-9.-]+$", var.flow_logs_s3_bucket_arn))
    error_message = "flow_logs_s3_bucket_arn must be a valid S3 bucket ARN (no key path)."
  }
}

variable "kms_key_arn" {
  type        = string
  default     = null
  description = <<-EOT
    ARN of a customer-managed KMS key for encrypting the CloudWatch flow log group.
    Required when flow_logs_cloudwatch_enabled = true. Must be in the same region,
    and its key policy must allow logs.<region>.amazonaws.com.

    [Devotica recommendation: a dedicated VPC logging key with rotation enabled]
    PCI-DSS 3.5: Strong cryptography required for stored audit data.
  EOT
  validation {
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[a-f0-9-]+$", var.kms_key_arn))
    error_message = "kms_key_arn must be a KMS key ARN (not an alias) or null."
  }
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags for all taggable resources. Supply Project, Owner, CostCenter and Repo. ManagedBy, Module and Environment are set by the module and cannot be overridden."
}

################################################################################
# GROUP B — Optional variables with secure/recommended defaults
################################################################################

variable "environment" {
  type        = string
  default     = "prod"
  description = <<-EOT
    Deployment environment. Used in resource naming, tags, and OPA policy evaluation.

    Options:
      "prod"    — Production. Full compliance checks enforced. [Devotica default]
      "staging" — Pre-production. Compliance checks enforced.
      "dev"     — Development. Relaxed defaults.
      "sandbox" — Ephemeral. Minimal cost configuration.
  EOT
  validation {
    condition     = contains(["prod", "staging", "dev", "sandbox"], var.environment)
    error_message = "environment must be one of: prod, staging, dev, sandbox."
  }
}

variable "enable_nat_gateway" {
  type        = bool
  default     = true
  description = <<-EOT
    Create an Internet Gateway, NAT subnets and one NAT Gateway per Availability Zone
    for inspected outbound internet access. Required when spoke VPCs send internet
    egress through this inspection VPC. When true, spoke_cidrs must be set so return
    traffic can be routed back through the firewall to the Transit Gateway.

    [Devotica recommendation: true for production hubs with egress traffic]
    Cost: Each NAT Gateway costs approximately $0.045/hour plus $0.045/GB processed.
          With 3 AZs, that is 3 NAT Gateways. Disable only for east-west-only hubs
          with no internet egress path.
  EOT
}

variable "flow_logs_cloudwatch_enabled" {
  type        = bool
  default     = false
  description = <<-EOT
    Enable VPC flow log delivery to CloudWatch in addition to S3.
    S3 delivery is always on. CloudWatch adds a live-query destination.

    [Devotica recommendation: true for production — enables real-time flow analysis]
    Cost: CloudWatch ingestion and storage charges apply. VPC flow logs are
          high volume. S3 alone is sufficient for compliance archival.
    Requires kms_key_arn to be set.
  EOT
}

variable "flow_logs_cloudwatch_retention_days" {
  type        = number
  default     = 365
  description = <<-EOT
    Retention in days for the CloudWatch flow log group.
    Only used when flow_logs_cloudwatch_enabled = true.

    [Devotica recommendation: 365 days (PCI-DSS 10.5.1 minimum)]
    Valid values: 30, 60, 90, 180, 365, 731.
    CERT-In Directions (Apr 2022): Minimum 180 days.
  EOT
  validation {
    condition     = contains([30, 60, 90, 180, 365, 731], var.flow_logs_cloudwatch_retention_days)
    error_message = "flow_logs_cloudwatch_retention_days must be one of: 30, 60, 90, 180, 365, 731."
  }
}

variable "flow_logs_s3_prefix" {
  type        = string
  default     = "vpc-flow-logs/"
  description = "S3 key prefix for VPC flow log objects. Must not start with '/' or 'AWSLogs' (reserved). Default: vpc-flow-logs/"
  validation {
    condition     = !startswith(var.flow_logs_s3_prefix, "/") && !startswith(var.flow_logs_s3_prefix, "AWSLogs")
    error_message = "flow_logs_s3_prefix must not start with '/' or 'AWSLogs'."
  }
}

variable "tgw_subnet_newbits" {
  type        = number
  default     = 4
  description = <<-EOT
    Number of bits to add to vpc_cidr for TGW attachment subnets.
    The result must be /28 or larger (AWS minimum for TGW attachment subnets).

    With a /23 VPC CIDR and newbits=4: subnets are /27 (32 addresses each).
    With a /24 VPC CIDR and newbits=4: subnets are /28 (16 addresses each).

    [Devotica recommendation: 4]
    Cost: No impact. TGW attachment subnets carry only TGW ENIs.
  EOT
}

variable "firewall_subnet_newbits" {
  type        = number
  default     = 4
  description = <<-EOT
    Number of bits to add to vpc_cidr for Network Firewall subnets.
    The result must be /28 or larger (AWS minimum for firewall subnets).

    [Devotica recommendation: 4]
  EOT
}

variable "nat_subnet_newbits" {
  type        = number
  default     = 3
  description = <<-EOT
    Number of bits to add to vpc_cidr for NAT Gateway subnets.
    These carry NAT Gateway ENIs only — no workloads.

    [Devotica recommendation: 3 (gives /26 from a /23 VPC)]
  EOT
}

variable "spoke_cidrs" {
  type        = list(string)
  default     = []
  description = <<-EOT
    List of spoke VPC CIDRs (and on-premises ranges) that this inspection VPC routes for.
    Used for two sets of routes:
      - firewall subnet route tables: spoke CIDR → Transit Gateway (after inspection);
      - NAT subnet route tables: spoke CIDR → firewall endpoint in the same AZ, so
        internet return traffic is inspected on the way back after de-NAT.

    Required when enable_nat_gateway = true. If empty with NAT disabled, firewall
    subnets get a single 0.0.0.0/0 → Transit Gateway route instead.

    Example: ["10.1.0.0/16", "10.2.0.0/16", "10.3.0.0/16"]
    A summary such as ["10.0.0.0/8"] works if it does not include vpc_cidr.

    [Devotica recommendation: list all spoke VPC CIDRs explicitly for auditability]
  EOT
  validation {
    condition     = alltrue([for c in var.spoke_cidrs : can(cidrhost(c, 0))]) && length(distinct(var.spoke_cidrs)) == length(var.spoke_cidrs)
    error_message = "All spoke_cidrs must be unique, valid CIDR notation."
  }
}

variable "alarm_sns_topic_arn" {
  type        = string
  default     = null
  description = <<-EOT
    SNS topic ARN for CloudWatch alarm notifications.
    When set (and enable_nat_gateway = true), the module creates per-AZ alarms for:
    - NAT Gateway ErrorPortAllocation (source-port exhaustion)
    - NAT Gateway PacketsDropCount (packets dropped by the NAT Gateway)

    [Devotica recommendation: always set for production]
    PCI-DSS 10.4.1.1: Automated mechanisms to review logs and security events.
    Cost: Standard CloudWatch alarm charges (two alarms per AZ).
  EOT
}

variable "tgw_propagation_route_table_ids" {
  type        = list(string)
  default     = []
  description = <<-EOT
    List of TGW route table IDs to propagate this attachment's CIDR into.
    Usually empty for an inspection VPC — spokes route to the TGW, not to this VPC
    directly. Leave empty unless your design requires explicit propagation.
    IDs must be known at plan time (they are for_each keys).

    [Devotica recommendation: leave empty for standard inspection VPC designs]
  EOT
  validation {
    condition     = alltrue([for id in var.tgw_propagation_route_table_ids : can(regex("^tgw-rtb-[0-9a-f]{8,17}$", id))])
    error_message = "tgw_propagation_route_table_ids must be TGW route table IDs."
  }
}
