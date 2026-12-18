# Fly.io Machines (BYOC)

[Prepare your Rocky workspace first](start.md)

## Set up a Fly organization <!-- account -->

Verify your Fly.io email. Open the Fly dashboard, select a dedicated organization or create one, then open **Billing**. Complete payment verification and check that Machines, volumes and registry pushes are available. Use a member allowed to create apps, push images and issue app deploy tokens. No Terraform, SSH key, domain or public IP is needed.

Install [flyctl](https://fly.io/docs/flyctl/install/). Reopen the shell if the installer changed your PATH and restore the Rocky exports. These commands use `fly`. If your installation provides only `flyctl`, substitute that executable. Clear any previous token from this shell so the CLI uses your browser login.

```bash
unset FLY_API_TOKEN
fly version
fly auth login
fly auth whoami
fly orgs list
```

**Pass** when your email and organization appear. Copy the **slug** from the organization list. Choose a globally unique lowercase app name using letters, digits and hyphens. Replace both placeholders below. This app must be disposable and empty.

## Create a dedicated Fly app <!-- setup -->

Use [apps create](https://fly.io/docs/flyctl/apps-create/) to reserve the app without deploying a web service.

```bash
export ROCKY_CLOUD=fly
export FLY_ORG="your-org-slug"
export FLY_APP="your-unique-rocky-app"
export LAB="$HOME/.rocky-tests/$ROCKY_WORKSPACE_ID/$ROCKY_CLOUD"
umask 077
mkdir -p "$HOME/.rocky-tests/$ROCKY_WORKSPACE_ID"
mkdir "$LAB"
fly apps create "$FLY_APP" --org "$FLY_ORG"
fly apps list --org "$FLY_ORG"
```

Verify your new app appears under the expected organization. If a name is taken, change `FLY_APP` and retry just the create and list commands. Keep the name for cleanup.

## Push to the Fly registry <!-- image -->

[Sign Docker into the registry](https://www.fly.io/docs/blueprints/using-the-fly-docker-registry/) and build from the root of your `rocky-byoc` clone. The app name is the registry path. Rocky will create Machines directly when you enable it.

```bash
fly auth docker
docker buildx build --platform linux/amd64 -t "registry.fly.io/$FLY_APP:rocky-sandbox" --push ./sandbox-image
docker buildx imagetools inspect "registry.fly.io/$FLY_APP:rocky-sandbox"
```

**Pass** when the push finishes and the tag resolves to a digest. If the registry denies access, verify the app owner and run `fly auth docker` again.

## Create and check the token <!-- access -->

Create a [deploy token](https://fly.io/docs/flyctl/tokens-create-deploy/) scoped to this one app, valid for 24 hours. Keep the full line including `FlyV1` and the space. Save the token directly in a private file. Your personal CLI login stays in use for cleanup.

```bash
fly tokens create deploy -a "$FLY_APP" --name rocky-smoke --expiry 24h > "$LAB/fly.token"
node scripts/check.mjs files fly
```

**Pass** means the app name is set and the scoped token file exists with private permissions. Rocky checks the app lookup when you save. If the token expires, replace it in the file and in Rocky.

## Connect Fly to Rocky <!-- connect -->

Open **Setup → Sandboxes → Fly.io**. Enable **Run reviews in sandboxes** and choose **Hosting → Your own Fly app** if shown. In **Fly app** enter the exact app name. Use a private editor to copy the contents of `fly.token` into **Fly token**. Leave the image override blank. Save when ready to start the billable build.

**Verify the connection.** After saving, check that Setup shows the correct active provider. If the credentials are refused, correct the indicated account, region, permissions or token before retrying. The file check alone cannot prove access.

[Run the live sandbox check](test.md)

## Verify Machines and volumes <!-- verify -->

```bash
fly machines list -a "$FLY_APP"
fly volumes list -a "$FLY_APP"
```

Expect a build Machine and then a saved base volume. The sandbox check should start a different Machine with a temporary copy. When the workspace is idle at pool minimum zero, verify the temporary Machine and forked volume disappear. Record the IDs if they remain.

## Troubleshooting <!-- troubleshooting -->

If the app lookup fails, check the exact app and token scope, expiry and prefix. If a Machine cannot start, check billing, capacity in the configured region, the registry tag and the Linux amd64 build. For a failed bootstrap, check Runners and the GitHub App’s access to `main`.

## Clean up Fly <!-- teardown -->

Turn **Run reviews in sandboxes** off, save and wait for active jobs and cleanup to finish. In Rocky **Secrets → Stored secrets** (`/console/secrets`) verify the masked hint and delete only the test token (default `fly_api_token`). Revoke the `rocky-smoke` deploy token in Fly’s token settings. Verify the organization and app name using your personal CLI session.

```bash
fly apps list --org "$FLY_ORG"
fly volumes list -a "$FLY_APP"
```

**Destructive.** Only after confirming this is your disposable test app and no data is needed, destroy it and follow the confirmation prompt.

```bash
fly apps destroy "$FLY_APP"
fly apps list --org "$FLY_ORG"
```

**Pass** when the test app is gone. Check the dashboard for remaining test volumes, Machines and charges. Remove the private test files including state backups only after confirming cleanup. Remove the GitHub installation’s test repo access when finished.
