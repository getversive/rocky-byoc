# Microsoft Azure VMs + Managed Disks — BYOC Setup & Testing Guide

Live web guide: [`https://rocky.getversive.com/docs/byoc/azure`](https://rocky.getversive.com/docs/byoc/azure)  
Terraform module: [`infra/terraform/azure`](../../infra/terraform/azure)

## 1. Prerequisites

- `terraform >= 1.6`, Azure CLI (`az login`), `docker` with `buildx`, and `jq`.

## 2. Deploy the Terraform Landing Zone

```hcl
terraform {
  required_version = ">= 1.6.0"
}

provider "azurerm" {
  features {}
}

module "rocky_sandbox" {
  # Or use a local clone path: source = "/path/to/rocky/infra/terraform/azure"
  source = "git::https://github.com/getversive/rocky.git//infra/terraform/azure?ref=main"

  workspace_id    = "t_your_workspace_id"
  location        = "westus2"
  default_vm_size = "Standard_D4s_v5"
}

output "rocky_provider_config" {
  value = module.rocky_sandbox.rocky_provider_config
}

output "acr_login_server" {
  value = module.rocky_sandbox.acr_login_server
}
```

```bash
terraform init
terraform apply
```

## 3. Create Scoped Service Principal & Push Image to ACR

```bash
export SUB_ID=$(terraform output -json rocky_provider_config | jq -r '.subscription_id')
export RG_NAME=$(terraform output -json rocky_provider_config | jq -r '.resource_group')
export ROLE_ID=$(terraform output -json rocky_provider_config | jq -r '.identity.role_definition_id')
export ACR_SERVER=$(terraform output -raw acr_login_server)

# Save the JSON output printed by this command:
az ad sp create-for-rbac \
  --name "rocky-sandbox-controller" \
  --role "$ROLE_ID" \
  --scopes "/subscriptions/$SUB_ID/resourceGroups/$RG_NAME"

az acr login --name "${ACR_SERVER%%.*}"

# Run from the Rocky repo root:
docker buildx build --platform linux/amd64 \
  -f infra/fly/Dockerfile \
  -t "$ACR_SERVER/rocky-sandbox:latest" \
  --push .
```

## 4. Connect in Rocky Setup

```bash
terraform output -json rocky_provider_config
```

1. Open `/console/setup?sandbox_provider=azure#sandboxes` (Azure VMs tab).
2. Check **Run reviews in sandboxes**.
3. Paste `rocky_provider_config` JSON and the JSON output of `az ad sp create-for-rbac` into **Azure service principal credentials (JSON)**.
4. Click **Save**. Rocky verifies Entra OAuth2 + Resource Group access live before saving.

## 5. Test & Verify in Azure

```bash
az vm list -g "$RG_NAME" -d -o table
az snapshot list -g "$RG_NAME" -o table
az disk list -g "$RG_NAME" -o table
az network nic list -g "$RG_NAME" -o table
```

Click **Check the sandbox** in Setup → Sandboxes and verify zero running VMs or orphaned NICs remain afterward.

## 6. Clean Teardown

Turn sandboxes **Off** in Setup → Sandboxes, then run:

```bash
terraform destroy
az ad sp delete --id "<appId-from-create-for-rbac>"
```
