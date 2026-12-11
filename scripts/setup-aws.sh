#!/usr/bin/env bash
# Turnkey AWS BYOC sandbox setup for Rocky (EC2 + KMS EBS + VPC/NAT + SSM + ECR).
set -euo pipefail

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
  --external-id <id>       ExternalId (>= 16 chars; required with --assume-role-arn)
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

if [[ -z "$WORKSPACE_ID" ]]; then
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
  if [[ ${#EXTERNAL_ID} -lt 16 ]]; then
    echo "Error: --external-id (at least 16 chars) is required with --assume-role-arn." >&2
    exit 1
  fi
fi

DEPLOY_DIR="$ROOT_DIR/deployments/aws-${WORKSPACE_ID}"
mkdir -p "$DEPLOY_DIR"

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
  external_id                       = "${EXTERNAL_ID}"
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
terraform -chdir="$DEPLOY_DIR" apply "${APPLY_ARGS[@]}"

ECR_URL="$(terraform -chdir="$DEPLOY_DIR" output -raw ecr_repository_url)"

if [[ "$SKIP_IMAGE" -eq 0 ]]; then
  echo "==> Logging into Amazon ECR ($ECR_URL) and pushing linux/amd64 sandbox image..."
  aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "${ECR_URL%%/*}"
  docker buildx build --platform linux/amd64 \
    -f "$ROOT_DIR/sandbox-image/Dockerfile" \
    -t "${ECR_URL}:rocky-sandbox" \
    --push "$ROOT_DIR/sandbox-image"
fi

echo ""
echo "========================================================================"
echo " AWS BYOC Ready! Paste these into Rocky Setup -> Sandboxes -> AWS EC2:"
echo " https://rocky.getversive.com/console/setup?sandbox_provider=aws#sandboxes"
echo "========================================================================"
echo ""
echo "--- 1. Terraform config JSON (rocky_provider_config) ---"
terraform -chdir="$DEPLOY_DIR" output -json rocky_provider_config
echo ""
if [[ "$CREATE_KEY" == "true" ]]; then
  echo "--- 2. AWS credentials (rocky_access_key_secret) ---"
  terraform -chdir="$DEPLOY_DIR" output -raw rocky_access_key_secret
  echo ""
fi
echo ""
echo "To tear down later: $ROOT_DIR/scripts/destroy.sh --cloud aws --workspace $WORKSPACE_ID"
