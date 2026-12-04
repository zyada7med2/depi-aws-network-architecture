# Infrastructure as Code (Terraform)

> **Status: complete.** All four project milestones are implemented in [`lab/`](lab/) — a single
> Terraform root, validated, and tested with mocked plans. This supersedes the module layout
> described below, which was the original plan.

## `lab/` — the implementation

```bash
cd lab
terraform init
terraform validate
terraform test        # mocked plans, no AWS account needed
```

| File | Contents |
| --- | --- |
| `network.tf` | Main VPC, three subnet tiers across two AZs, routes, NAT gateways, endpoints, ACLs |
| `transit.tf` | Spoke VPCs, Transit Gateway and its route tables, VPC peering |
| `workload.tf` | Launch template, Auto Scaling, load balancer, PostgreSQL, IAM, application |
| `edge.tf` | CloudFront, private S3 origin with OAC, WAF, optional Route 53 |
| `observability.tf` | Flow Logs, CloudTrail, Glue/Athena, alarm to SNS to SQS, quarantine group |
| `vpn.tf` | Site-to-Site VPN and Client VPN, with generated keys and certificates |
| `versions.tf`, `variables.tf`, `output.tf` | Provider pins, inputs, outputs |
| `guest/` | Instance bootstrap script, application source, branch gateway configuration |

## Superseded layout

The original plan below used numbered reusable modules. The implementation instead uses one root
split by topic, which keeps cross-resource references direct and lets the whole environment be
planned as a unit.

- **`environments/`** — the original intent was per-environment root modules (`dev/`, `prod/`).
  Not used; a single lab root is deployed and torn down as a whole.
- **`modules/`** — the original intent was `01-vpc-core`, `02-hybrid-transit-gateway`,
  `03-edge-security-waf`, `04-monitoring-ir`. The equivalent code now lives in the files above.
