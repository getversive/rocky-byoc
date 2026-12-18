#!/usr/bin/env bash
# Turnkey Microsoft Azure BYOC sandbox setup for Rocky (Dedicated RG + VNet/NAT + ACR + Scoped RBAC SP).
set -euo pipefail
umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE_ID=""
LOCATION="westus2"
VM_SIZE="Standard_D4s_v5"
PLAN_ONLY=0
SKIP_IMAGE=0
SKIP_SP=0
AUTO_APPROVE=0

usage() {
  cat <<EOF
Usage: $0 --workspace <t_workspace_id> [options]

Options:
  --workspace <id>   Rocky workspace ID (required, e.g. t_abc123)
  --location <loc>   Azure region/location (default: westus2)
  --vm-size <sku>    Default Azure VM SKU (default: Standard_D4s_v5)
  --plan-only        Run terraform plan only (creates no Azure resources)
  --skip-image       Skip building and pushing the sandbox image to ACR
  --skip-sp          Skip creating the Entra Service Principal
  --yes              Pass -auto-approve to terraform apply
  -h, --help         Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workspace) WORKSPACE_ID="$2"; shift 2 ;;
    --location) LOCATION="$2"; shift 2 ;;
    --vm-size) VM_SIZE="$2"; shift 2 ;;
    --plan-only) PLAN_ONLY=1; shift ;;
    --skip-image) SKIP_IMAGE=1; shift ;;
    --skip-sp) SKIP_SP=1; shift ;;
    --yes) AUTO_APPROVE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ ! "$WORKSPACE_ID" =~ ^[a-zA-Z0-9_-]{3,48}$ ]]; then
  echo "Error: --workspace is required." >&2
  usage
  exit 1
fi

for cmd in terraform az jq; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "Error: '$cmd' is required but not installed." >&2; exit 1; }
done
if [[ "$SKIP_IMAGE" -eq 0 && "$PLAN_ONLY" -eq 0 ]]; then
  command -v docker >/dev/null 2>&1 || { echo "Error: 'docker' is required to push the sandbox image (or pass --skip-image)." >&2; exit 1; }
fi

DEPLOY_DIR="$ROOT_DIR/deployments/azure-${WORKSPACE_ID}"
mkdir -p "$DEPLOY_DIR"
chmod 700 "$DEPLOY_DIR"

SUBSCRIPTION=$(az account show --query id -o tsv)
test -n "$SUBSCRIPTION"
if [[ -n "${ARM_SUBSCRIPTION_ID:-}" && "$ARM_SUBSCRIPTION_ID" != "$SUBSCRIPTION" ]]; then
  echo "FAIL  Select the same subscription in az and ARM_SUBSCRIPTION_ID." >&2
  exit 1
fi
cat > "$DEPLOY_DIR/main.tf" <<EOF
terraform {
  required_version = ">= 1.6.0"
}

provider "azurerm" {
  features {}
  subscription_id = "${SUBSCRIPTION}"
}

module "rocky_sandbox" {
  source = "../../terraform/azure"

  workspace_id    = "${WORKSPACE_ID}"
  location        = "${LOCATION}"
  default_vm_size = "${VM_SIZE}"
}

output "rocky_provider_config" {
  value = module.rocky_sandbox.rocky_provider_config
}

output "acr_login_server" {
  value = module.rocky_sandbox.acr_login_server
}
EOF

echo "==> Checking Azure subscription..."
az account show --query '{name:name, id:id, tenantId:tenantId}' -o table

echo "==> Initializing Terraform in $DEPLOY_DIR"
terraform -chdir="$DEPLOY_DIR" init

if [[ "$PLAN_ONLY" -eq 1 ]]; then
  terraform -chdir="$DEPLOY_DIR" plan
  exit 0
fi

APPLY_ARGS=()
[[ "$AUTO_APPROVE" -eq 1 ]] && APPLY_ARGS+=(-auto-approve)
terraform -chdir="$DEPLOY_DIR" apply ${APPLY_ARGS[@]+"${APPLY_ARGS[@]}"}

PROVIDER_JSON="$(terraform -chdir="$DEPLOY_DIR" output -json rocky_provider_config)"
SUB_ID="$(printf '%s' "$PROVIDER_JSON" | jq -r '.subscription_id')"
RG_NAME="$(printf '%s' "$PROVIDER_JSON" | jq -r '.resource_group')"
ROLE_ID="$(printf '%s' "$PROVIDER_JSON" | jq -r '.identity.role_definition_id')"
ACR_SERVER="$(terraform -chdir="$DEPLOY_DIR" output -raw acr_login_server)"

if [[ "$SKIP_SP" -eq 0 && ! -s "$DEPLOY_DIR/controller.json" ]]; then
  echo "==> Creating scoped Entra Service Principal bound ONLY to $RG_NAME..."
  az ad sp create-for-rbac \
    --name "rocky-sandbox-controller-${WORKSPACE_ID}" \
    --role "$ROLE_ID" \
    --scopes "/subscriptions/${SUB_ID}/resourceGroups/${RG_NAME}" --output json > "$DEPLOY_DIR/controller.json"
  test -s "$DEPLOY_DIR/controller.json"
fi

if [[ "$SKIP_IMAGE" -eq 0 ]]; then
  echo "==> Logging into ACR ($ACR_SERVER) and pushing linux/amd64 sandbox image..."
  az acr login --name "${ACR_SERVER%%.*}"
  docker buildx build --platform linux/amd64 \
    -f "$ROOT_DIR/sandbox-image/Dockerfile" \
    -t "${ACR_SERVER}/rocky-sandbox:latest" \
    --push "$ROOT_DIR/sandbox-image"
fi

terraform -chdir="$DEPLOY_DIR" output -json rocky_provider_config > "$DEPLOY_DIR/provider.json"
test -s "$DEPLOY_DIR/provider.json"
echo "PASS  Terraform applied. Open the provider and any controller files privately in $DEPLOY_DIR."
if [[ "$SKIP_IMAGE" -eq 1 ]]; then echo "SKIP  Image upload"; fi
echo "Verify access and the sandbox separately in https://rocky.getversive.com/console/setup?sandbox_provider=azure#sandboxes"
echo "Teardown after review: $ROOT_DIR/scripts/destroy.sh --cloud azure --workspace $WORKSPACE_ID"
