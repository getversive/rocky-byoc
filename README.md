# Rocky BYOC — Bring Your Own Cloud Sandbox Infrastructure

Self-contained Terraform landing zones, sandbox container image (`sandbox-image/`), and one-command setup scripts for running Rocky's ephemeral PR review sandboxes inside your own **AWS**, **Google Cloud**, **Microsoft Azure**, or **Fly.io** account.

## Quick Start

Clone this repository and run the setup script for your cloud:

```bash
# AWS EC2 + EBS + SSM
./scripts/setup-aws.sh --workspace t_your_workspace_id --region us-west-2

# Google Cloud Compute Engine (GCE)
./scripts/setup-gcp.sh --workspace t_your_workspace_id --project my-rocky-sandboxes --region us-west1 --zone us-west1-b

# Microsoft Azure VMs + Managed Disks
./scripts/setup-azure.sh --workspace t_your_workspace_id --location westus2

# Fly.io Machines (no Terraform required)
./scripts/setup-fly.sh --app my-rocky-sandboxes
```

Every setup script supports `--plan-only` (preview Terraform plan without creating resources) and `--skip-image` (skip building/pushing the container image).

## What Each Script Does

1. **Verifies CLI prerequisites** (`terraform >= 1.6`, `docker buildx`, `jq`, and the cloud CLI).
2. **Generates a workspace deployment directory** under `deployments/<cloud>-<workspace_id>/` (gitignored so Terraform state is never committed).
3. **Applies the auditable Terraform landing zone** creating:
   - Isolated private VPC / VNet with **zero inbound ports** (no SSH port 22).
   - Managed NAT egress for outbound HTTPS only (enforced further inside every VM by Rocky's outbound allowlist).
   - Private container registry (ECR / Artifact Registry / ACR) and KMS encryption key for golden snapshots.
   - Least-privilege runtime identity scoped strictly to Rocky-tagged resources (AWS) or a dedicated project/Resource Group (GCP/Azure).
4. **Builds & pushes the Rocky sandbox image** (`sandbox-image/Dockerfile`, `linux/amd64`) to your private registry.
5. **Prints the exact values to paste into Rocky** at `https://rocky.getversive.com/console/setup#sandboxes`:
   - `rocky_provider_config` JSON
   - Narrow runtime credential (never cloud admin credentials)

## Repository Layout

```text
rocky-byoc/
├── scripts/
│   ├── setup-aws.sh       # End-to-end AWS landing zone + ECR push
│   ├── setup-gcp.sh       # End-to-end GCP landing zone + Artifact Registry push
│   ├── setup-azure.sh     # End-to-end Azure landing zone + scoped SP + ACR push
│   ├── setup-fly.sh       # End-to-end Fly.io app + image push + deploy token
│   └── destroy.sh         # Clean teardown helper
├── terraform/
│   ├── aws/               # EC2 + KMS EBS + VPC/NAT + SSM + tag-scoped IAM + ECR
│   ├── gcp/               # Shielded GCE + CMEK PD + VPC/Cloud NAT + custom IAM + AR
│   ├── azure/             # Dedicated RG + VNet/NAT + NSG + ACR + custom RBAC role
│   ├── shared/            # Cloud-agnostic VM cloud-init template
│   └── terraform.test.mjs # Structural, security-invariant, and shell syntax checks
├── sandbox-image/         # Rocky Linux sandbox container image & egress filter
└── docs/                  # Per-cloud setup, verification, and troubleshooting guides
```

## Teardown

1. Turn sandboxes **Off** in Rocky (`Setup → Sandboxes`) so no new VMs are created during teardown.
2. Run:

```bash
./scripts/destroy.sh --cloud aws --workspace t_your_workspace_id
# or: --cloud gcp | azure | fly
```

## Local Validation

```bash
node --test 'terraform/*.test.mjs' 'sandbox-image/*.test.mjs'
for script in scripts/*.sh; do bash -n "$script"; done
```
