# Rocky BYOC Sandbox Infrastructure (Terraform)

This directory defines the canonical, auditable **landing-zone infrastructure** that Rocky sandboxes run inside when a workspace brings its own cloud account (**AWS**, **Google Cloud**, or **Azure**).

## Two-layer BYOC architecture (why Terraform is for the landing zone, not per-PR VMs)

Rocky separates cloud infrastructure into two distinct lifecycles:

1. **Layer 1 — Landing Zone (Terraform, run once per workspace/region):**
   Creates the durable, security-audited boundary inside the customer's cloud account:
   - Dedicated isolated VPC / VNet and private subnet with **zero public inbound ports** (no SSH, no exposed services).
   - Managed NAT egress so VMs reach outbound HTTPS only (enforced further inside each VM by Rocky's `rocky-sandbox` network namespace allowlist proxy).
   - Dedicated container image registry (ECR / Artifact Registry / ACR) holding the Rocky sandbox image (`infra/fly/Dockerfile`).
   - Customer-managed KMS / encryption key for golden disk snapshots (`SandboxImage.providerRef`).
   - **Least-privilege control-plane identity** scoped strictly to Rocky-tagged resources (`rocky:managed = true`, `rocky:workspace = <tenant_id>`) so Rocky can create, snapshot, exec on, and destroy *only its own* ephemeral review VMs — never touching production workloads.
   - **Zero-privilege sandbox VM identity** (IMDSv2 hop-limit 1 on AWS, blocked metadata endpoints inside the sandbox network namespace on all three clouds) so untrusted PR code can never escalate to cloud credentials.

2. **Layer 2 — Ephemeral Per-PR Sandboxes (Direct cloud REST APIs from Rocky's Worker):**
   On each pull request, Rocky's Cloudflare Worker (`apps/worker/src/sandbox/provider.ts`) calls the cloud provider's native REST API using the narrow runtime credential output by Terraform — **not** `terraform apply` per PR (which would add 30–90s of state locking overhead per review):
   - **Golden build (`ROCKY_MODE=build`):** Boots a build VM on a fresh data disk, runs profile bootstrap, stops the VM, creates an encrypted disk snapshot (`providerRef`), and deletes the build VM.
   - **PR review run (`ROCKY_MODE=run`):** Clones the golden snapshot into a fast ephemeral data disk, launches a VM in the Terraform-created private subnet with `shared/cloud-init.sh.tftpl` injecting `/etc/rocky/*`, drops root privileges before repo code runs, and destroys the VM + cloned disk as soon as the review finishes.
   - **Zero-SSH remote exec (`exec` / `readFile`):** Uses native cloud agent channels (AWS SSM Run Command, GCP OS Config / runner control channel, Azure VM Run Command) so port 22 never needs to be opened.

## Onboarding paths (managed vs. BYOC)

- **Default (zero setup):** Workspaces start immediately on Rocky-managed models and Rocky-managed execution without configuring cloud credentials.
- **BYOC Path A — Inspect & Apply (recommended for security-sensitive teams):** The customer runs `terraform apply` in their own terminal or CI from `infra/terraform/<cloud>/`, inspects the exact IAM scope, and pastes only the resulting `rocky_provider_config` output into **Settings → Sandboxes**. Rocky never sees admin cloud credentials.
- **BYOC Path B — Guided bootstrap (optional):** A workspace supplies a short-lived bootstrap credential; a one-shot Rocky bootstrap job runs the exact same module here, saves only the least-privilege runtime outputs, and discards the bootstrap credential.

## Directory layout

```text
infra/terraform/
├── README.md
├── shared/
│   └── cloud-init.sh.tftpl     # Cloud-agnostic VM bootstrap (mounts /data, blocks IMDS, starts Rocky container)
├── aws/                        # EC2 + EBS Snapshots + VPC/NAT + SSM + tag-scoped IAM Role + ECR + KMS
│   └── examples/basic/main.tf
├── gcp/                        # GCE + PD Snapshots + VPC/Cloud NAT + scoped Service Account + Artifact Registry + KMS
│   └── examples/basic/main.tf
├── azure/                      # Azure VMs + Managed Disk Snapshots + dedicated RG/VNet/NAT + scoped RBAC + ACR
│   └── examples/basic/main.tf
└── terraform.test.mjs          # Structural, security-invariant, and shell syntax validation tests
```

## Standardized output contract (`rocky_provider_config`)

Every cloud module exports a `rocky_provider_config` output object with consistent metadata (`provider`, `schema_version`, `workspace_id`, `region`, `network`, `compute`, `storage`, `identity`, `tags`) so Rocky's Worker can validate and configure `aws`, `gcp`, and `azure` providers uniformly behind `SandboxProvider`.

## Validation

```sh
# Structural, security-policy, and cloud-init syntax checks (runs without Terraform installed)
node --test 'infra/terraform/*.test.mjs'

# When Terraform >= 1.6 (or OpenTofu) is installed:
for dir in infra/terraform/aws infra/terraform/gcp infra/terraform/azure; do
  (cd "$dir" && terraform fmt -check -recursive && terraform init -backend=false && terraform validate)
done
```
