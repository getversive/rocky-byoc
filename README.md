# Set up Rocky

[Copy the coding agent prompt](https://rocky.getversive.com/agent-setup) or read [prompt.md](docs/agent-setup/prompt.md). For reviews without a sandbox, connect [GitHub](https://rocky.getversive.com/console/setup) and [a model](docs/byok.md). You can skip this clone and the cloud steps.

## Try the sample locally

With Git, Node.js 24 or later, npm and Google Chrome installed, run the following in Bash on macOS or Linux.

```bash
git clone https://github.com/getversive/rocky-byoc.git
cd rocky-byoc
npm ci --ignore-scripts
node scripts/check.mjs browser
```

Look for **PASS** and **$30 → $13 → $30**. This checks the normal checkout, an intentional bug, the fix and the offline checklist. No keys or cloud account are used. You can also open [the sample](scripts/fixture/index.html) or [the checklist](docs/BYOC-TESTING-GUIDE.html) in Chrome from your clone.

## Run a sandbox

Choose **one** provider. Start with [workspace preparation](docs/start.md), skipping the clone if you already have it. Grant the GitHub App access to a separate test repository containing only the sample index.html. Follow your provider's guide in order, including the linked [live test](docs/test.md) and cleanup. The web editions include all steps on one page.

| Provider | Local guide | Web guide | Credential to enter privately in Rocky |
| --- | --- | --- | --- |
| Fly.io | [Fly](docs/fly.md) | [Step by step](https://rocky.getversive.com/docs/byoc/fly) | App-scoped deploy token |
| AWS | [AWS](docs/aws.md) | [Step by step](https://rocky.getversive.com/docs/byoc/aws) | Controller access key ID and secret |
| Google Cloud | [GCP](docs/gcp.md) | [Step by step](https://rocky.getversive.com/docs/byoc/gcp) | Controller service account key |
| Azure | [Azure](docs/azure.md) | [Step by step](https://rocky.getversive.com/docs/byoc/azure) | Controller app ID, tenant and client secret |

The web guides use [sandbox-image](sandbox-image/) for every Docker build. For AWS, GCP and Azure, [prepare-cloud.mjs](scripts/prepare-cloud.mjs) copies the [Terraform modules](terraform/) to a new private directory under `~/.rocky-tests`. Use that directory and its state for teardown. Fly needs no Terraform. Do not mix the guides with the separate scripts/setup-*.sh workflow, which uses its own deployments directory.

- `node scripts/check.mjs files aws` (or `gcp`, `azure`, `fly`) checks the selected configuration and local file permissions after the guide's exports. Rocky verifies access when you save.
- `node scripts/check.mjs sandbox --run` starts a **billable** sandbox check after the image is ready. Use this or the console button once. Verify the run URL and machine cleanup.
- Exit code 0 indicates success for the requested check, 1 a failed test, and 2 missing or invalid setup. **SKIP** identifies evidence still needed.

Keep secrets, plans and Terraform state private. Never paste them into a coding agent. Cloud charges for networking, storage and registries can continue while idle. Turn off sandboxes, wait for active jobs to finish and follow the teardown section of the same guide. Check billing even after a failed test.

## Existing shell automation

For an existing `scripts/setup-*.sh` deployment, keep using its original `deployments/` directory and `scripts/destroy.sh` with the same arguments. Run the appropriate script with `--help` to inspect options. The Terraform wrappers support `--plan-only`. The Fly wrapper creates a fresh app and requires a unique name. The wrappers now save credentials in private, ignored files in the deployment folder. Keep that folder outside synchronized storage. Remove the controller credentials and any Entra registration separately when finished.

## Validate the modules and scripts locally

```bash
node --test 'terraform/*.test.mjs' 'sandbox-image/*.test.mjs'
for script in scripts/*.sh; do bash -n "$script"; done
```
