# Microsoft Azure VMs + Managed Disks

[Prepare your Rocky workspace first](start.md)

## Activate a subscription <!-- account -->

Sign in to the Azure portal. In **Subscriptions**, activate an isolated subscription with billing enabled and set a Cost Management budget alert. Record its subscription ID and directory (Microsoft Entra tenant). Under **Quotas → Compute**, check West US 2 for at least four available total regional vCPUs and four DSv5 family vCPUs for `Standard_D4s_v5`. Check that this subscription allows that size in the region.

You need permission to register Entra applications and create a service principal in this directory. Separately, your deploying user needs to register providers, create a resource group, custom roles and role assignments, manage VMs, networking, identities and Container Registry, and push images. Subscription Owner in a dedicated lab can handle resource administration. Ask a directory administrator if app registrations are restricted.

Install the current [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli), sign in and [select the subscription](https://learn.microsoft.com/en-us/cli/azure/account). Replace the placeholder with the subscription ID from the portal.

```bash
az version
az login
az account list --output table
az account set --subscription "YOUR_SUBSCRIPTION_ID"
ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
export ARM_SUBSCRIPTION_ID ROCKY_CLOUD=azure
az account show --query '{subscription:id,tenant:tenantId,state:state}' -o table
terraform version
jq --version
```

Verify both IDs and `Enabled`. If the subscription is missing, sign in with `az login --tenant YOUR_TENANT_ID`. [Register the resource providers](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/resource-providers-and-types) in that subscription. Wait until all four show `Registered`.

```bash
for ns in Microsoft.Compute Microsoft.Network Microsoft.ManagedIdentity Microsoft.ContainerRegistry; do
  az provider register --namespace "$ns" --wait
  az provider show --namespace "$ns" --query '[namespace,registrationState]' -o tsv
done
```

## Create the controller identity <!-- identity -->

Create one [service principal](https://learn.microsoft.com/en-us/cli/azure/create-an-azure-service-principal-azure-cli) with a unique name and no role. The private JSON contains its password. The second command looks up the service principal’s **object ID** for Terraform. This differs from the `appId` used at login. Save the filename for cleanup even if later steps fail.

```bash
umask 077
mkdir -p "$HOME/.rocky-tests/$ROCKY_WORKSPACE_ID"
SP_NAME="rocky-smoke-$(date +%s)"
export AZURE_CREDENTIALS_FILE="$HOME/.rocky-tests/$ROCKY_WORKSPACE_ID/$SP_NAME.json"
az ad sp create-for-rbac --name "$SP_NAME" --output json > "$AZURE_CREDENTIALS_FILE"
```

```bash
APP_ID=$(jq -er '.appId' "$AZURE_CREDENTIALS_FILE")
AZURE_PRINCIPAL_ID=$(az ad sp show --id "$APP_ID" --query id -o tsv)
export AZURE_PRINCIPAL_ID
az ad sp show --id "$APP_ID" --query '{name:displayName,app:appId,object:id}' -o table
```

**Pass** when the new name and both IDs are visible. If the directory needs time to update, retry only the lookup block. Never give the controller a subscription-wide role.

## Prepare the resource group <!-- terraform -->

The helper uses the selected subscription and passes `rocky_controller_principal_id` to Terraform. It creates the scoped custom role assignment in the new resource group.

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

## Check the scoped login <!-- access -->

```bash
export ROCKY_PROVIDER_CONFIG="$LAB/provider.json"
terraform -chdir="$LAB" output -json rocky_provider_config > "$ROCKY_PROVIDER_CONFIG"
RG_NAME=$(jq -er '.resource_group' "$ROCKY_PROVIDER_CONFIG")
node scripts/check.mjs files azure
```

**Pass** means the config matches the subscription and workspace and both files are private and nonempty. Rocky checks resource group access when you save. If access fails, check the scoped role assignment and allow time for it to take effect.

## Push to Container Registry <!-- sp-acr -->

Follow the [ACR login flow](https://learn.microsoft.com/en-us/azure/container-registry/container-registry-get-started-docker-cli) with your deploying user. Run from the root of your `rocky-byoc` clone.

```bash
ACR_SERVER=$(terraform -chdir="$LAB" output -raw acr_login_server)
az acr login --name "${ACR_SERVER%%.*}"
docker buildx build --platform linux/amd64 -t "$ACR_SERVER/rocky-sandbox:latest" --push ./sandbox-image
az acr repository show-tags --name "${ACR_SERVER%%.*}" --repository rocky-sandbox -o table
```

**Pass** when `latest` is listed. If push is denied, ask for registry push permissions on the deploying user. The VM identity only needs to pull.

## Connect Azure to Rocky <!-- connect -->

Open **Setup → Sandboxes → Azure**. Enable **Run reviews in sandboxes**. From a private editor copy `provider.json` into **Terraform config JSON (rocky_provider_config)** and the entire `rocky-smoke-…json` file at `AZURE_CREDENTIALS_FILE` into **Azure service principal credentials (JSON)**. It contains `appId`, `password` and `tenant`. Leave image and manual overrides blank. Save when ready to start the billable build.

**Verify the connection.** After saving, check that Setup shows the correct active provider. If the credentials are refused, correct the indicated account, region, permissions or token before retrying. The file check alone cannot prove access.

[Run the live sandbox check](test.md)

## Verify VMs and disks <!-- verify -->

```bash
az vm list -g "$RG_NAME" -d -o table
az disk list -g "$RG_NAME" -o table
az snapshot list -g "$RG_NAME" -o table
az network nic list -g "$RG_NAME" -o table
```

Expect a private VM without a public IP during setup. In the resource group’s **Activity log**, check successful VM creation and Run Command operations. A NAT gateway can have a public IP. After the run, expect a saved base snapshot and no test VM, temporary disks or orphan network interfaces.

## Troubleshooting <!-- troubleshooting -->

For `AuthorizationFailed` check the tenant, exact object ID and resource group scope. For provider registration errors verify the selected subscription before repeating registration. For `SkuNotAvailable` or quota errors check West US 2 capacity. For image pull errors inspect the VM identity’s AcrPull assignment and the registry tag.

## Clean up Azure <!-- teardown -->

Turn **Run reviews in sandboxes** off and save. Wait for jobs and cleanup to finish. In Rocky **Secrets → Stored secrets** (`/console/secrets`) verify the masked hint and delete only the test credential (default `azure_sandbox_credentials`). Keep your own CLI login for teardown. Terraform manages the foundation. Machines, disks and base snapshots created later by Rocky need separate verification. Check the group for any leftover VM, disk, snapshot or network interface. Verify each belongs to this test before removing it.

Check your signed-in account and the original `LAB` path again. Review the destroy plan, then run the interactive destroy and confirm only the dedicated test resources.

```bash
terraform -chdir="$LAB" plan -destroy
```

Proceed only when the proposed deletions match your disposable test resources.

```bash
terraform -chdir="$LAB" destroy
terraform -chdir="$LAB" state list
```

**Pass** when destroy succeeds, the state list is empty and the cloud console confirms the billable resources are gone. Confirm the resource group, public IP, NAT gateway and registry are gone.

**The Entra application was created separately.** In Microsoft Entra ID → App registrations, find the exact `appId` recorded above. Verify its display name, revoke the client secret and delete only that disposable registration. Confirm the associated enterprise application is gone as well. Remove the private test files including state backups only after confirming cleanup. Remove the GitHub installation’s test repo access when finished.
