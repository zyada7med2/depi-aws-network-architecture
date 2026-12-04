# DEPI Capstone Project: Secure AWS Network Architecture & Hybrid Connectivity

> **Program:** Digital Egypt Pioneers Initiative (DEPI)  
> **Track:** AWS Security Cloud Computing  
> **Status:** 🟢 Design, diagrams and Terraform implementation complete  
> **IaC Status:** ✅ Complete and validated in [`terraform/lab/`](terraform/lab/) · validated and mock-tested, not left running  

---

## 📌 Project Overview

This repository hosts the graduation capstone project for the **AWS Security Cloud Computing Track** under the **Digital Egypt Pioneers Initiative (DEPI)**.

Our team is designing and implementing a **Secure AWS Network Architecture with Hybrid Connectivity** modeled after enterprise-grade AWS Well-Architected Security principles. The goal is to build a reliable, segmented cloud network capable of securely interconnecting multiple environments, defending against web-layer threats, and detecting anomalous traffic.

---

## 🚦 Current State

All four milestones are implemented.

| Milestone | Delivered |
| :--- | :--- |
| **Week 1 — Network foundation** | VPC `10.0.0.0/16`, public/app/data tiers across two Availability Zones, per-AZ NAT gateways, security groups, subnet ACLs, Internet Gateway, S3 and SSM endpoints |
| **Week 2 — Hybrid connectivity** | Transit Gateway with two spokes and explicit route tables, VPC peering, Site-to-Site VPN, Client VPN |
| **Week 3 — Edge security** | CloudFront with a private S3 origin and OAC, WAF at edge and regional scope, optional Route 53 |
| **Week 4 — Monitoring & response** | VPC Flow Logs, CloudTrail, Glue/Athena, CloudWatch alarm to SNS to SQS, quarantine group and incident runbook |

**Where things live**

- **Implementation:** [`terraform/lab/`](terraform/lab/) — one Terraform root, validated, with mock-tested plans
- **Architecture diagrams:** [`docs/diagrams/`](docs/diagrams/) — five diagrams in SVG and PNG
- **Full project report (Arabic):** [`docs/project-report-arabic.md`](docs/project-report-arabic.md)
- **Requirements and design:** [`docs/02-requirements/`](docs/02-requirements/) and [`docs/03-design/`](docs/03-design/)

**Verification status.** The configuration passes `terraform validate` and mocked plan tests in two scenarios — defaults, and everything enabled including both VPNs. The web and database path was exercised on a deployed account. The VPN tunnels are configured but no client has been connected through them.

---

## 🎯 Target Architecture Vision

The target architecture is an enterprise **Hub-and-Spoke** topology designed to scale securely:

```mermaid
flowchart TB
    subgraph Edge[" 🛡️ Edge Layer (Planned) "]
        CF["CloudFront & Route 53"] --> WAF["AWS WAF"]
    end

    subgraph Core_VPC[" ☁️ Core VPC Environment (Week 1 focus) "]
        ALB["Application Load Balancer"]
        subgraph Subnets["Multi-AZ Subnets"]
            direction TB
            Pub["Public Subnets (ALB & NAT)"]
            App["Private App Subnets (EC2)"]
            DB["Isolated Data Subnets (RDS)"]
        end
        ALB --> App
        App --> DB
    end

    subgraph Hub[" 🔄 Central Hub (Phase 2) "]
        TGW["AWS Transit Gateway"]
    end

    subgraph OnPrem[" 🏢 Corporate Network (Phase 2) "]
        CGW["Customer Gateway (Site-to-Site VPN)"]
    end

    Edge -.-> ALB
    Core_VPC <===> Hub
    Hub <===> OnPrem
```

---

## 📦 Implementation

The Terraform configuration is in [`terraform/lab/`](terraform/lab/). It is one root, split by
topic, and runs with no manual inputs — the machine image is discovered automatically, VPN keys
and certificates are generated, and the tunnel software installs at boot.

```bash
cd terraform/lab
terraform init
terraform apply
```

See that directory's README for prerequisites, verification steps and teardown.

---

## 🗺️ Project Roadmap

| Phase | Milestone | Delivered |
| :---: | :--- | :---: |
| **Phase 0** | Proposal, architecture, workspace | ✅ |
| **Week 1** | Core VPC foundation | ✅ |
| **Week 2** | Hybrid connectivity and hub routing | ✅ |
| **Week 3** | Edge security and content delivery | ✅ |
| **Week 4** | Observability and incident response | ✅ |

---

> **Design vs. Implemented** are tracked separately throughout. The architecture was specified
> before the build; the implementation in [`terraform/lab/`](terraform/lab/) now covers all four
> milestones.

---

## 📁 Repository Structure

```text
depi-aws-network-architecture/
├── .github/                     # Pull request template
├── architecture/                # Target architecture spec & CIDR allocation plan
├── docs/
│   ├── 01-planning/             # Proposal and project plan
│   ├── 02-requirements/         # Functional and non-functional requirements
│   ├── 03-design/               # Architecture design and draw.io source
│   ├── diagrams/                # Five architecture diagrams (SVG + PNG)
│   ├── project-report-arabic.md # Full project report in Arabic
│   └── week-1-vpc-core.md       # Week 1 design notes
├── terraform/
│   └── lab/                     # Complete Terraform implementation
│       ├── network.tf           # VPC, subnets, routes, NAT, endpoints, ACLs
│       ├── transit.tf           # Spokes, Transit Gateway, peering
│       ├── workload.tf          # ALB, Auto Scaling, RDS, IAM, application
│       ├── edge.tf              # CloudFront, private S3 origin, WAF, DNS
│       ├── observability.tf     # Flow Logs, CloudTrail, Athena, alarms
│       ├── vpn.tf               # Site-to-Site and Client VPN
│       ├── guest/               # Instance bootstrap and gateway configuration
│       └── tests_smoke.tftest.hcl
├── .gitignore
├── CONTRIBUTING.md
└── README.md
```

---

## 🌿 Team Workflow

To ensure smooth collaboration across the team:
- The `main` branch tracks verified, review-approved milestones.
- Work for the current sprint is developed in feature branches (e.g., `feat/week-1-vpc-subnets`).
- Each feature must be tested and reviewed before merging into `main`.
- See [`CONTRIBUTING.md`](CONTRIBUTING.md) for branch naming, commit conventions, and the PR process.

---

## 📜 Acknowledgments

Developed as part of the **Digital Egypt Pioneers Initiative (DEPI)**, sponsored by the **Ministry of Communications and Information Technology (MCIT)**, Egypt.
