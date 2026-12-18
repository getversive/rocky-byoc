#!/usr/bin/env bash
# Turnkey Fly.io BYOC sandbox setup for Rocky (no Terraform required).
set -euo pipefail
umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLY_APP=""
FLY_ORG=""
SKIP_IMAGE=0

usage() {
  cat <<EOF
Usage: $0 --app <fly_app_name> [options]

Options:
  --app <name>    Globally unique lowercase Fly app name (required)
  --org <slug>    Fly organization slug (optional; uses your default Fly org if omitted)
  --skip-image    Skip building and pushing the sandbox image to registry.fly.io
  -h, --help      Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) FLY_APP="$2"; shift 2 ;;
    --org) FLY_ORG="$2"; shift 2 ;;
    --skip-image) SKIP_IMAGE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ ! "$FLY_APP" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
  echo "Error: --app is required." >&2
  usage
  exit 1
fi

command -v fly >/dev/null 2>&1 || { echo "Error: 'fly' (flyctl) is required." >&2; exit 1; }
if [[ "$SKIP_IMAGE" -eq 0 ]]; then
  command -v docker >/dev/null 2>&1 || { echo "Error: 'docker' is required (or pass --skip-image)." >&2; exit 1; }
fi

echo "==> Creating Fly app '$FLY_APP'..."
CREATE_ARGS=("$FLY_APP")
[[ -n "$FLY_ORG" ]] && CREATE_ARGS+=(--org "$FLY_ORG")
DEPLOY_DIR="$ROOT_DIR/deployments/fly-$FLY_APP"
mkdir -p "$ROOT_DIR/deployments"
mkdir "$DEPLOY_DIR"
fly apps create "${CREATE_ARGS[@]}" || { rmdir "$DEPLOY_DIR"; echo "FAIL  Could not create a new app. No image or token was issued." >&2; exit 1; }

if [[ "$SKIP_IMAGE" -eq 0 ]]; then
  echo "==> Pushing linux/amd64 Rocky sandbox image to registry.fly.io/$FLY_APP:rocky-sandbox..."
  fly auth docker
  docker buildx build --platform linux/amd64 \
    -f "$ROOT_DIR/sandbox-image/Dockerfile" \
    -t "registry.fly.io/${FLY_APP}:rocky-sandbox" \
    --push "$ROOT_DIR/sandbox-image"
fi

echo "==> Minting app-scoped Fly deploy token..."
fly tokens create deploy -a "$FLY_APP" --name rocky-smoke --expiry 24h > "$DEPLOY_DIR/fly.token"
test -s "$DEPLOY_DIR/fly.token"

echo ""
echo "========================================================================"
echo " PASS  Fly app created. Paste into Setup -> Sandboxes -> Fly Machines:"
echo " https://rocky.getversive.com/console/setup?sandbox_provider=fly#sandboxes"
echo "========================================================================"
echo "Fly app:   $FLY_APP"
echo "Open $DEPLOY_DIR/fly.token privately. The token expires in 24 hours."
echo ""
echo "To tear down later: $ROOT_DIR/scripts/destroy.sh --cloud fly --app $FLY_APP"
