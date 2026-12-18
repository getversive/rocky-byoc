# Google Cloud Compute Engine (GCE)

[Prepare your Rocky workspace first](start.md)

## Create a Google Cloud project <!-- account -->

Sign in to Google Cloud Console. Finish payment verification in **Billing**, create a billing account if necessary and set a budget alert. Open the project picker, choose **New project**, create a dedicated test project and select it. Copy the unique **Project ID** from the dashboard. The display name and numeric project number will not work here. Under **Billing → My projects**, [link the project to billing](https://docs.cloud.google.com/billing/docs/how-to/modify-project).

Use the project creator or an approved test administrator able to enable services, create custom roles and service accounts, issue keys, edit project IAM and manage Compute Engine, VPC, KMS and Artifact Registry. In **IAM & Admin → Quotas & System Limits** check for four spare N2 vCPUs in `us-west1` and SSD capacity. This guide uses `n2-standard-4` in `us-west1-b`.

**Check key policy before spending.** In **IAM & Admin → Organization Policies** check the effective [service account key restrictions](https://docs.cloud.google.com/organization-policy/restrict-service-accounts). This adapter requires a service account key. If creation is blocked, ask for an approved isolated project that permits it or test a different cloud. Keep organization safeguards enabled.

Install the [Google Cloud CLI](https://docs.cloud.google.com/sdk/docs/install-sdk). Replace the project ID below. The first login supplies gcloud and Docker. The [application default login](https://docs.cloud.google.com/docs/authentication/set-up-adc-local-dev-environment) supplies Terraform. Choose the same Google account in both browser windows.

```bash
export ROCKY_CLOUD=gcp GCP_PROJECT="your-project-id"
gcloud auth login
gcloud config set project "$GCP_PROJECT"
gcloud auth list --filter=status:ACTIVE
gcloud projects describe "$GCP_PROJECT" --format='value(projectId,lifecycleState)'
terraform version
jq --version
```

Verify the account and `ACTIVE` project. In **APIs & Services → Library** enable Service Usage API if needed. [Enable the other services](https://docs.cloud.google.com/service-usage/docs/enable-disable) and wait for completion.

```bash
gcloud services enable serviceusage.googleapis.com cloudresourcemanager.googleapis.com \
  compute.googleapis.com artifactregistry.googleapis.com cloudkms.googleapis.com \
  iam.googleapis.com osconfig.googleapis.com --project="$GCP_PROJECT"
gcloud auth application-default login
gcloud auth application-default set-quota-project "$GCP_PROJECT"
gcloud compute machine-types describe n2-standard-4 --zone=us-west1-b
```

**Pass** when no service reports a billing or permission error and the machine type is listed. If quota project assignment fails, check `serviceusage.services.use` on this project.

## Prepare Compute Engine <!-- terraform -->

The helper selects this project, sets `create_service_account_key = true` and uses a dedicated controller. Its project-level permissions are why this test needs a separate project.

Run the local helper once. It copies the shipped Terraform module into a private directory and writes provider settings. It stops if the directory exists. For a resumed test, restore your exports, check that `LAB` points at the original state and skip the helper.

```bash
export LAB="$HOME/.rocky-tests/$ROCKY_WORKSPACE_ID/$ROCKY_CLOUD"
node scripts/prepare-cloud.mjs
```

Check the printed path matches `LAB`. Review the [Terraform plan](https://developer.hashicorp.com/terraform/cli/commands/plan) and confirm the intended account and region. For a fresh test expect only additions. Stop if anything would be replaced or destroyed.

```bash
terraform -chdir="$LAB" init
terraform -chdir="$LAB" validate
terraform -chdir="$LAB" plan -out=review.tfplan
```

**Billable.** Applying the saved plan starts creating resources immediately without another prompt. Only run this block after reviewing the plan. Keep the state and plan private. If apply fails, fix the reported issue and plan again in the same directory or go straight to cleanup.

```bash
terraform -chdir="$LAB" apply review.tfplan
```

## Check the service account <!-- access -->

```bash
export ROCKY_PROVIDER_CONFIG="$LAB/provider.json"
export GCP_CREDENTIALS_FILE="$LAB/controller.base64"
terraform -chdir="$LAB" output -json rocky_provider_config > "$ROCKY_PROVIDER_CONFIG"
terraform -chdir="$LAB" output -raw rocky_controller_service_account_key_json > "$GCP_CREDENTIALS_FILE"
node scripts/check.mjs files gcp
```

**Pass** means the config matches the project and workspace and both files are private and nonempty. Treat the entire base64 file as a private key. Rocky checks zone access when you save. Never paste your own Google login credentials into Rocky.

## Push to Artifact Registry <!-- image -->

[Configure Docker](https://docs.cloud.google.com/artifact-registry/docs/docker/authentication) for the regional registry and approve the Docker config update. Run from the root of your `rocky-byoc` clone.

```bash
AR_URL=$(terraform -chdir="$LAB" output -raw artifact_registry_url)
gcloud auth configure-docker us-west1-docker.pkg.dev
docker buildx build --platform linux/amd64 -t "$AR_URL/rocky-sandbox:latest" --push ./sandbox-image
gcloud artifacts docker images describe "$AR_URL/rocky-sandbox:latest"
```

**Pass** when the registry reports the image digest. A denied push usually means the signed-in user needs Artifact Registry write access or Docker is configured for a different hostname.

## Connect Google Cloud <!-- connect -->

Open **Setup → Sandboxes → Google Cloud**. Enable **Run reviews in sandboxes**. In a private editor copy the contents of `provider.json` into **Terraform config JSON (rocky_provider_config)** and the contents of `controller.base64` into **GCP service account key (JSON or base64)**. Leave manual overrides and image blank. Save when ready for the billable build.

**Verify the connection.** After saving, check that Setup shows the correct active provider. If the credentials are refused, correct the indicated account, region, permissions or token before retrying. The file check alone cannot prove access.

[Run the live sandbox check](test.md)

## Verify instances and disks <!-- verify -->

```bash
gcloud compute instances list --project="$GCP_PROJECT"
gcloud compute disks list --project="$GCP_PROJECT"
gcloud compute snapshots list --project="$GCP_PROJECT"
```

During a build expect a private VM with a blank external IP column. Replace the instance name below with that live VM’s name to inspect its runner signals. Skip this command if the VM already disappeared.

```bash
gcloud compute instances get-guest-attributes INSTANCE_NAME --zone=us-west1-b --query-path=rocky/ --project="$GCP_PROJECT"
```

Check Compute Engine for a ready base snapshot encrypted with the test KMS key. After the run, temporary instances and cloned disks should disappear.

## Troubleshooting <!-- troubleshooting -->

For `SERVICE_DISABLED` confirm the service is enabled in the target project. For `PERMISSION_DENIED` check which identity failed and allow IAM propagation. A KMS error can indicate the Compute Engine or registry service agent lacks access to the key. For missing guest attributes, wait for startup and inspect serial output, Cloud NAT and registry pulls.

## Clean up Google Cloud <!-- teardown -->

Turn **Run reviews in sandboxes** off and save. Wait for jobs and cleanup to finish. In Rocky **Secrets → Stored secrets** (`/console/secrets`) verify the masked hint and delete only the test credential (default `gcp_service_account_key`). Keep your own CLI login for teardown. Terraform manages the foundation. Machines, disks and base snapshots created later by Rocky need separate verification. Inspect the dedicated project for leftover instances, disks and snapshots before deleting just the test resources.

Check your signed-in account and the original `LAB` path again. Review the destroy plan, then run the interactive destroy and confirm only the dedicated test resources.

```bash
terraform -chdir="$LAB" plan -destroy
```

Proceed only when the proposed deletions match your disposable test resources.

```bash
terraform -chdir="$LAB" destroy
terraform -chdir="$LAB" state list
```

**Pass** when destroy succeeds, the state list is empty and the cloud console confirms the billable resources are gone. Check Cloud NAT, disks, Artifact Registry and service account keys. Project APIs can remain enabled and [KMS key versions](https://docs.cloud.google.com/kms/docs/destroy-restore) can have a destruction delay. Inspect Billing and, if the project is disposable, verify its ID and shut it down in **IAM & Admin → Settings**. Revoke the local application default login if created only for this test. Remove the private test files including state backups only after confirming cleanup. Remove the GitHub installation’s test repo access when finished.
