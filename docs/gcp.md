# Google Cloud Compute Engine (GCE) — BYOC Setup & Testing Guide

Live web guide: [`https://rocky.getversive.com/docs/byoc/gcp`](https://rocky.getversive.com/docs/byoc/gcp)  
Terraform module: [`infra/terraform/gcp`](../../infra/terraform/gcp)

## 1. Prerequisites

- `terraform >= 1.6`, `gcloud` CLI (`gcloud auth application-default login`), `docker` with `buildx`, and `jq`.
- Recommended: use a dedicated GCP project for Rocky sandboxes.

## 2. Deploy the Terraform Landing Zone

```hcl
terraform {
  required_version = ">= 1.6.0"
}

provider "google" {
  project = "my-rocky-sandboxes"
  region  = "us-west1"
}

module "rocky_sandbox" {
  # Or use a local clone path: source = "/path/to/rocky/infra/terraform/gcp"
  source = "git::https://github.com/getversive/rocky.git//infra/terraform/gcp?ref=main"

  project_id                 = "my-rocky-sandboxes"
  workspace_id               = "t_your_workspace_id"
  region                     = "us-west1"
  zone                       = "us-west1-b"
  default_machine_type       = "n2-standard-4"
  create_service_account_key = true
}

output "rocky_provider_config" {
  value = module.rocky_sandbox.rocky_provider_config
}

output "rocky_controller_service_account_key_json" {
  value     = module.rocky_sandbox.rocky_controller_service_account_key_json
  sensitive = true
}

output "artifact_registry_url" {
  value = module.rocky_sandbox.artifact_registry_url
}
```

```bash
terraform init
terraform apply
```

## 3. Build & Push the Sandbox Image to Artifact Registry

```bash
export AR_URL=$(terraform output -raw artifact_registry_url)
export GCP_REGION=$(terraform output -json rocky_provider_config | jq -r '.region')
export GCP_PROJECT=$(terraform output -json rocky_provider_config | jq -r '.project_id')
export GCP_ZONE=$(terraform output -json rocky_provider_config | jq -r '.zone')

gcloud auth configure-docker "$GCP_REGION-docker.pkg.dev"

# Run from the Rocky repo root:
docker buildx build --platform linux/amd64 \
  -f infra/fly/Dockerfile \
  -t "$AR_URL/rocky-sandbox:latest" \
  --push .
```

## 4. Connect in Rocky Setup

```bash
terraform output -json rocky_provider_config
terraform output -raw rocky_controller_service_account_key_json
```

1. Open `/console/setup?sandbox_provider=gcp#sandboxes` (Google Cloud tab).
2. Check **Run reviews in sandboxes**.
3. Paste `rocky_provider_config` JSON and the base64 (or raw JSON) service account key.
4. Click **Save**. Rocky signs a WebCrypto RS256 JWT, exchanges an OAuth2 token, and verifies `compute.zones.get` live before saving.

## 5. Test & Verify in Google Cloud

```bash
# Confirm ephemeral VMs have NO EXTERNAL_IP
gcloud compute instances list --project "$GCP_PROJECT" \
  --filter='labels.rocky_managed=true'

# Inspect zero-SSH Guest Attributes published during a golden build
gcloud compute instances get-guest-attributes <vm-name> \
  --project "$GCP_PROJECT" --zone "$GCP_ZONE" --query-path="rocky/"

# Confirm CMEK golden snapshot after build seals
gcloud compute snapshots list --project "$GCP_PROJECT" \
  --filter='labels.rocky_managed=true'
```

Click **Check the sandbox** in Setup → Sandboxes and confirm zero running instances remain afterward.

## 6. Clean Teardown

Turn sandboxes **Off** in Setup → Sandboxes, then run `terraform destroy`.
