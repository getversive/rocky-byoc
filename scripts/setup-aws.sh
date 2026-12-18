#!/usr/bin/env bash
# Turnkey AWS BYOC sandbox setup for Rocky (EC2 + KMS EBS + VPC/NAT + SSM + ECR).
set -euo pipefail
umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE_ID=""
REGION="us-west-2"
INSTANCE_TYPE="c7i.xlarge"
PRINCIPAL_ARN=""
EXTERNAL_ID=""
PLAN_ONLY=0
SKIP_IMAGE=0
AUTO_APPROVE=0

usage() {
  cat <<EOF
Usage: $0 --workspace <t_workspace_id> [options]

Options:
  --workspace <id>         Rocky workspace ID (required, e.g. t_abc123)
  --region <region>        AWS region (default: us-west-2)
  --instance-type <type>   Default EC2 instance type (default: c7i.xlarge)
  --assume-role-arn <arn>  Use cross-account STS AssumeRole instead of IAM access key
  --external-id <id>       Optional compatibility flag, must equal the Rocky workspace ID
  --plan-only              Run terraform plan only (creates no AWS resources)
  --skip-image             Skip building and pushing the sandbox Docker image to ECR
  --yes                    Pass -auto-approve to terraform apply
  -h, --help               Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workspace) WORKSPACE_ID="$2"; shift 2 ;;
    --region) REGION="$2"; shift 2 ;;
    --instance-type) INSTANCE_TYPE="$2"; shift 2 ;;
    --assume-role-arn) PRINCIPAL_ARN="$2"; shift 2 ;;
    --external-id) EXTERNAL_ID="$2"; shift 2 ;;
    --plan-only) PLAN_ONLY=1; shift ;;
    --skip-image) SKIP_IMAGE=1; shift ;;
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

for cmd in terraform aws jq; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "Error: '$cmd' is required but not installed." >&2; exit 1; }
done
if [[ "$SKIP_IMAGE" -eq 0 && "$PLAN_ONLY" -eq 0 ]]; then
  command -v docker >/dev/null 2>&1 || { echo "Error: 'docker' is required to push the sandbox image (or pass --skip-image)." >&2; exit 1; }
fi

CREATE_KEY="true"
if [[ -n "$PRINCIPAL_ARN" ]]; then
  CREATE_KEY="false"
  if [[ -n "$EXTERNAL_ID" && "$EXTERNAL_ID" != "$WORKSPACE_ID" ]]; then
    echo "Error: Rocky uses the workspace ID as the external ID." >&2
    exit 1
  fi
fi

DEPLOY_DIR="$ROOT_DIR/deployments/aws-${WORKSPACE_ID}"
mkdir -p "$DEPLOY_DIR"
chmod 700 "$DEPLOY_DIR"

cat > "$DEPLOY_DIR/main.tf" <<EOF
terraform {
  required_version = ">= 1.6.0"
}

provider "aws" {
  region = "${REGION}"
}

module "rocky_sandbox" {
  source = "../../terraform/aws"

  workspace_id                      = "${WORKSPACE_ID}"
  region                            = "${REGION}"
  default_instance_type             = "${INSTANCE_TYPE}"
  create_iam_access_key             = ${CREATE_KEY}
  rocky_control_plane_principal_arn = "${PRINCIPAL_ARN}"
}

output "rocky_provider_config" {
  value = module.rocky_sandbox.rocky_provider_config
}

output "rocky_access_key_secret" {
  value     = module.rocky_sandbox.rocky_access_key_secret
  sensitive = true
}

output "ecr_repository_url" {
  value = module.rocky_sandbox.ecr_repository_url
}
EOF

echo "==> Checking AWS identity..."
aws sts get-caller-identity --output table

echo "==> Initializing Terraform in $DEPLOY_DIR"
terraform -chdir="$DEPLOY_DIR" init

if [[ "$PLAN_ONLY" -eq 1 ]]; then
  terraform -chdir="$DEPLOY_DIR" plan
  exit 0
fi

APPLY_ARGS=()
[[ "$AUTO_APPROVE" -eq 1 ]] && APPLY_ARGS+=(-auto-approve)
terraform -chdir="$DEPLOY_DIR" apply ${APPLY_ARGS[@]+"${APPLY_ARGS[@]}"}

ECR_URL="$(terraform -chdir="$DEPLOY_DIR" output -raw ecr_repository_url)"

if [[ "$SKIP_IMAGE" -eq 0 ]]; then
  echo "==> Logging into Amazon ECR ($ECR_URL) and pushing linux/amd64 sandbox image..."
  aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "${ECR_URL%%/*}"
  docker buildx build --platform linux/amd64 \
    -f "$ROOT_DIR/sandbox-image/Dockerfile" \
    -t "${ECR_URL}:rocky-sandbox" \
    --push "$ROOT_DIR/sandbox-image"
fi

terraform -chdir="$DEPLOY_DIR" output -json rocky_provider_config > "$DEPLOY_DIR/provider.json"
test -s "$DEPLOY_DIR/provider.json"
if [[ "$CREATE_KEY" == "true" ]]; then
  terraform -chdir="$DEPLOY_DIR" output -raw rocky_access_key_secret > "$DEPLOY_DIR/controller.secret"
  test -s "$DEPLOY_DIR/controller.secret"
fi
echo "PASS  Terraform applied. Open the provider and any controller files privately in $DEPLOY_DIR."
if [[ "$SKIP_IMAGE" -eq 1 ]]; then echo "SKIP  Image upload"; fi
echo "Verify access and the sandbox separately in https://rocky.getversive.com/console/setup?sandbox_provider=aws#sandboxes"
echo "Teardown after review: $ROOT_DIR/scripts/destroy.sh --cloud aws --workspace $WORKSPACE_ID"
