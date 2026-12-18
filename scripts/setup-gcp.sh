#!/usr/bin/env bash
# Turnkey Google Cloud BYOC sandbox setup for Rocky (Shielded GCE + CMEK PD + Cloud NAT + Artifact Registry).
set -euo pipefail
umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE_ID=""
PROJECT_ID=""
REGION="us-west1"
ZONE="us-west1-b"
MACHINE_TYPE="n2-standard-4"
PLAN_ONLY=0
SKIP_IMAGE=0
AUTO_APPROVE=0

usage() {
  cat <<EOF
Usage: $0 --workspace <t_workspace_id> --project <gcp_project_id> [options]

Options:
  --workspace <id>        Rocky workspace ID (required, e.g. t_abc123)
  --project <id>          Google Cloud project ID (required)
  --region <region>       GCP region (default: us-west1)
  --zone <zone>           GCE zone (default: us-west1-b)
  --machine-type <type>   Default GCE machine type (default: n2-standard-4)
  --plan-only             Run terraform plan only (creates no GCP resources)
  --skip-image            Skip building and pushing the sandbox image to Artifact Registry
  --yes                   Pass -auto-approve to terraform apply
  -h, --help              Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workspace) WORKSPACE_ID="$2"; shift 2 ;;
    --project) PROJECT_ID="$2"; shift 2 ;;
    --region) REGION="$2"; shift 2 ;;
    --zone) ZONE="$2"; shift 2 ;;
    --machine-type) MACHINE_TYPE="$2"; shift 2 ;;
    --plan-only) PLAN_ONLY=1; shift ;;
    --skip-image) SKIP_IMAGE=1; shift ;;
    --yes) AUTO_APPROVE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ ! "$WORKSPACE_ID" =~ ^[a-zA-Z0-9_-]{3,48}$ || -z "$PROJECT_ID" ]]; then
  echo "Error: --workspace and --project are required." >&2
  usage
  exit 1
fi

for cmd in terraform gcloud jq; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "Error: '$cmd' is required but not installed." >&2; exit 1; }
done
if [[ "$SKIP_IMAGE" -eq 0 && "$PLAN_ONLY" -eq 0 ]]; then
  command -v docker >/dev/null 2>&1 || { echo "Error: 'docker' is required to push the sandbox image (or pass --skip-image)." >&2; exit 1; }
fi

DEPLOY_DIR="$ROOT_DIR/deployments/gcp-${WORKSPACE_ID}"
mkdir -p "$DEPLOY_DIR"
chmod 700 "$DEPLOY_DIR"

cat > "$DEPLOY_DIR/main.tf" <<EOF
terraform {
  required_version = ">= 1.6.0"
}

provider "google" {
  project = "${PROJECT_ID}"
  region  = "${REGION}"
}

provider "google-beta" {
  project = "${PROJECT_ID}"
  region  = "${REGION}"
}

module "rocky_sandbox" {
  source = "../../terraform/gcp"

  project_id                 = "${PROJECT_ID}"
  workspace_id               = "${WORKSPACE_ID}"
  region                     = "${REGION}"
  zone                       = "${ZONE}"
  default_machine_type       = "${MACHINE_TYPE}"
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
EOF

echo "==> Initializing Terraform in $DEPLOY_DIR"
terraform -chdir="$DEPLOY_DIR" init

if [[ "$PLAN_ONLY" -eq 1 ]]; then
  terraform -chdir="$DEPLOY_DIR" plan
  exit 0
fi

APPLY_ARGS=()
[[ "$AUTO_APPROVE" -eq 1 ]] && APPLY_ARGS+=(-auto-approve)
terraform -chdir="$DEPLOY_DIR" apply ${APPLY_ARGS[@]+"${APPLY_ARGS[@]}"}

AR_URL="$(terraform -chdir="$DEPLOY_DIR" output -raw artifact_registry_url)"

if [[ "$SKIP_IMAGE" -eq 0 ]]; then
  echo "==> Configuring Docker for Artifact Registry ($REGION-docker.pkg.dev) and pushing linux/amd64 image..."
  gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet
  docker buildx build --platform linux/amd64 \
    -f "$ROOT_DIR/sandbox-image/Dockerfile" \
    -t "${AR_URL}/rocky-sandbox:latest" \
    --push "$ROOT_DIR/sandbox-image"
fi

terraform -chdir="$DEPLOY_DIR" output -json rocky_provider_config > "$DEPLOY_DIR/provider.json"
test -s "$DEPLOY_DIR/provider.json"
terraform -chdir="$DEPLOY_DIR" output -raw rocky_controller_service_account_key_json > "$DEPLOY_DIR/controller.base64"
test -s "$DEPLOY_DIR/controller.base64"
echo "PASS  Terraform applied. Open the provider and any controller files privately in $DEPLOY_DIR."
if [[ "$SKIP_IMAGE" -eq 1 ]]; then echo "SKIP  Image upload"; fi
echo "Verify access and the sandbox separately in https://rocky.getversive.com/console/setup?sandbox_provider=gcp#sandboxes"
echo "Teardown after review: $ROOT_DIR/scripts/destroy.sh --cloud gcp --workspace $WORKSPACE_ID"
