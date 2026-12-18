# Rocky Terraform modules

Read the [workspace guide](../docs/start.md) first. Use the guide for [AWS](../docs/aws.md), [Google Cloud](../docs/gcp.md) or [Azure](../docs/azure.md) to prepare your private Terraform directory. You need one provider per test. Fly.io skips Terraform.

Terraform creates the network, registry, permissions and storage resources. Rocky builds a base image and manages temporary machines and disks for individual reviews. The guides explain which resources may persist and how to remove them. Keep state and credentials outside version control. Review the plan before applying or destroying anything.

## Directory layout

```text
terraform/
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
node --test 'terraform/*.test.mjs'

# When Terraform >= 1.6 (or OpenTofu) is installed:
for dir in terraform/aws terraform/gcp terraform/azure; do
  (cd "$dir" && terraform fmt -check -recursive && terraform init -backend=false && terraform validate)
done
```
