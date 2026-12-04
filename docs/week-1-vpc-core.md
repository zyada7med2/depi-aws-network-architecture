# Week 1: VPC Core Architecture & Security Foundation

> **Scope:** Week 1 deliverables.
> Later milestones (Transit Gateway, hybrid connectivity, edge security, observability) are
> specified in [`architecture/README.md`](../architecture/README.md).
> The values below match the implementation in [`terraform/lab/network.tf`](../../terraform/lab/network.tf).

## 🎯 Objectives
- Build a production-grade VPC with high availability across 2 Availability Zones.
- Segment subnets into Public (ALB, NAT), Private App (compute), and Isolated Data (RDS) tiers.
- Eliminate bastion jump boxes and direct SSH/RDP ports using **AWS Systems Manager (SSM) Session Manager**.
- Implement defense-in-depth using stateful Security Groups and stateless NACLs.

---

## 📐 Network Architecture Overview

- **VPC CIDR:** `10.0.0.0/16` (`us-east-1`)

### CIDR Allocation Rule

The third octet encodes the **tier**; the fourth octet encodes the **Availability Zone**:

| Third octet | Tier |
| :--- | :--- |
| `0–9`   | Public / ingress |
| `10–19` | Private application |
| `20–29` | Isolated data |
| `250–255` | Transit (Transit Gateway attachment) |

Fourth octet: `1` = AZ-A, `2` = AZ-B, `0` and `3` remain free for a third zone.

### Week 1 Subnets

| Tier | AZ-A (`us-east-1a`) | AZ-B (`us-east-1b`) | Default route |
| :--- | :--- | :--- | :--- |
| **Public** | `10.0.1.0/24` | `10.0.2.0/24` | `0.0.0.0/0` → IGW |
| **Private App** | `10.0.11.0/24` | `10.0.12.0/24` | `0.0.0.0/0` → NAT in the same zone |
| **Isolated Data** | `10.0.21.0/24` | `10.0.22.0/24` | none |

> `10.0.0.0/24`, `10.0.10.0/24` and `10.0.20.0/24` are left free so a third zone can be added
> later without renumbering anything.

---

## 🔀 Week 1 Management Access (SSM)

Engineers reach private instances with `aws ssm start-session`. The SSM agent never listens
for inbound connections; it dials outward.

- No SSH/RDP ports are opened anywhere. No SSH keys. No bastion host.
- Private interface endpoints for `ssm` and `ssmmessages` are created inside the application
  subnets with private DNS enabled, so the agent reaches the service without using the NAT.
- Instances require an IAM instance profile granting Session Manager registration and the
  messaging channels. A correct network path alone is not sufficient — permission, path and a
  running agent are three separate requirements.

---

## 🔒 Security Group Chaining Matrix

| Security Group | Ingress From | Ingress Ports | Egress |
| :--- | :--- | :--- | :--- |
| **`sg-alb`** | CloudFront origin-facing addresses | TCP 80, 443 | → `sg-app` TCP 8080 |
| **`sg-app`** | `sg-alb` ONLY | TCP 8080 | TCP 443 → endpoint group and S3 prefix list |
| **`sg-data`** | `sg-app` ONLY | TCP 5432 (Postgres) | None |

**Notes**
- The load balancer keeps a direct HTTPS listener on 443 with a generated certificate, and a
  plain HTTP listener on 80 that only CloudFront's address range may use.
- `sg-app` egress is restricted to TCP 443 toward the endpoint security group and the S3
  managed prefix list — not `0.0.0.0/0`.
- The Isolated Data tier has no egress and no route to the internet.

---

## 🧪 Verification & Acceptance Criteria
- [ ] HTTP traffic from CloudFront reaches the load balancer on port 80; direct HTTPS works on 443.
- [ ] Direct internet inbound to the App servers is completely blocked.
- [ ] Database instances cannot initiate any outbound traffic to the public internet.
- [ ] Engineers connect to private EC2 instances via `aws ssm start-session` with no SSH keys.
- [ ] `sg-app` accepts inbound traffic only from `sg-alb`, on TCP 8080 only.
