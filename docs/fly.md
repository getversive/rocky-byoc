# Fly.io Machines (BYOC) — Setup & Testing Guide

Live web guide: [`https://rocky.getversive.com/docs/byoc/fly`](https://rocky.getversive.com/docs/byoc/fly)

## 1. Prerequisites

- `flyctl` installed and authenticated (`fly auth login`).
- `docker` with `buildx`.

## 2. Create Fly App, Push Sandbox Image & Mint Deploy Token

```bash
export FLY_APP="my-rocky-sandboxes"
fly apps create "$FLY_APP"

fly auth docker
# Run from the Rocky repo root:
docker buildx build --platform linux/amd64 \
  -f infra/fly/Dockerfile \
  -t "registry.fly.io/$FLY_APP:rocky-sandbox" \
  --push .

fly tokens create deploy -a "$FLY_APP"
```

## 3. Connect in Rocky Setup

1. Open `/console/setup?sandbox_provider=fly#sandboxes`.
2. Check **Run reviews in sandboxes**, select **Your own Fly app**, enter your app name and `FlyV1 ...` deploy token, and click **Save**.

## 4. Test & Verify on Fly.io

```bash
fly volumes list -a "$FLY_APP"
fly machines list -a "$FLY_APP"
```

Once the golden volume finishes building, click **Check the sandbox** in Setup → Sandboxes and verify zero running machines remain afterward.

## 5. Clean Teardown

Turn sandboxes **Off** in Setup → Sandboxes, then run `fly apps destroy "$FLY_APP"`.
