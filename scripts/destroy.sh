#!/usr/bin/env bash
# Safe teardown helper for Rocky BYOC deployments (AWS, GCP, Azure, or Fly.io).
set -euo pipefail
umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLOUD=""
WORKSPACE_ID=""
FLY_APP=""
AUTO_APPROVE=0

usage() {
  cat <<EOF
Usage:
  $0 --cloud <aws|gcp|azure> --workspace <t_workspace_id> [--yes]
  $0 --cloud fly --app <fly_app_name> [--yes]

Remember to turn Sandboxes Off in Rocky Setup -> Sandboxes first so no new VMs are created during teardown.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cloud) CLOUD="$2"; shift 2 ;;
    --workspace) WORKSPACE_ID="$2"; shift 2 ;;
    --app) FLY_APP="$2"; shift 2 ;;
    --yes) AUTO_APPROVE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

case "$CLOUD" in
  aws|gcp|azure)
    if [[ ! "$WORKSPACE_ID" =~ ^[a-zA-Z0-9_-]{3,48}$ ]]; then
      echo "Error: --workspace is required for $CLOUD teardown." >&2
      exit 1
    fi
    DEPLOY_DIR="$ROOT_DIR/deployments/${CLOUD}-${WORKSPACE_ID}"
    if [[ ! -d "$DEPLOY_DIR" ]]; then
      echo "Error: deployment directory not found: $DEPLOY_DIR" >&2
      exit 1
    fi
    ARGS=()
    [[ "$AUTO_APPROVE" -eq 1 ]] && ARGS+=(-auto-approve)
    terraform -chdir="$DEPLOY_DIR" destroy ${ARGS[@]+"${ARGS[@]}"}
    if [[ "$CLOUD" == "azure" ]]; then
      echo "Review the exact Entra app ID in $DEPLOY_DIR/controller.json before removing the dedicated test registration."
    fi
    ;;
  fly)
    if [[ ! "$FLY_APP" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
      echo "Error: --app is required for fly teardown." >&2
      exit 1
    fi
    ARGS=("$FLY_APP")
    [[ "$AUTO_APPROVE" -eq 1 ]] && ARGS+=(-y)
    fly apps destroy ${ARGS[@]+"${ARGS[@]}"}
    ;;
  *)
    usage
    exit 1
    ;;
esac
