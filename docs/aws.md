# AWS EC2 + EBS + SSM

[Prepare your Rocky workspace first](start.md)

## Set up AWS access <!-- account -->

Finish account activation and payment verification. Enable MFA for the root user, set a billing budget alert and choose a dedicated test account. Use Oregon (`us-west-2`) for this walkthrough. Under **Service Quotas → Amazon EC2** check for at least four spare Standard On-Demand vCPUs for a `c7i.xlarge`. Also check VPC, Elastic IP and NAT gateway capacity.

For a new organization, open [IAM Identity Center](https://docs.aws.amazon.com/singlesignon/latest/userguide/enable-identity-center.html) in the management account. Enable the organization instance and create an organization if prompted. Choose **Users → Add user**, enter your email and accept the invitation. Complete password and MFA enrollment. If your organization already manages sign-in, ask its administrator for access to the test account.

Under **Permission sets**, create or choose a deployment permission set. In **AWS accounts**, [assign the test user](https://docs.aws.amazon.com/singlesignon/latest/userguide/assignusers.html) to the dedicated account with that permission set. The deployer needs VPC, EC2, EBS, IAM roles, policies, instance profiles, user and access key creation, PassRole, KMS, ECR and SSM access. A temporary administrator permission set is an option only inside an isolated test account. Keep these privileges out of Rocky.

Install [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html). Copy the access portal start URL and SSO region from Identity Center Settings. In the [SSO wizard](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html) enter `rocky-test` as session name, paste the URL, enter that SSO region, accept the default registration scope, approve in the browser and choose the test account and deployment role. Set default client region to `us-west-2` and format to `json`.

```bash
aws --version
aws configure sso --profile rocky-test
export AWS_PROFILE=rocky-test AWS_REGION=us-west-2 ROCKY_CLOUD=aws
aws sso login --profile "$AWS_PROFILE"
aws sts get-caller-identity
terraform version
jq --version
```

**Pass** when `Account` matches the 12-digit test account and `Arn` names the expected role. If another identity appears, start a clean shell without old AWS keys and repeat sign-in. Never create root access keys.

## Prepare EC2 and ECR <!-- terraform -->

This test uses `create_iam_access_key = true` for a dedicated controller. Its access key ID is in the import JSON. The secret goes into a separate file. For an existing cross-account role, follow your administrator’s trust setup instead of creating another key.

```bash
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export AWS_ACCOUNT_ID
```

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

## Check the controller key <!-- access -->

```bash
export ROCKY_PROVIDER_CONFIG="$LAB/provider.json"
export AWS_CREDENTIALS_FILE="$LAB/controller.secret"
terraform -chdir="$LAB" output -json rocky_provider_config > "$ROCKY_PROVIDER_CONFIG"
terraform -chdir="$LAB" output -raw rocky_access_key_secret > "$AWS_CREDENTIALS_FILE"
node scripts/check.mjs files aws
```

**Pass** means the config matches this account and workspace and both files are private and nonempty. Rocky checks whether the controller can read the subnet when you save. Allow time for IAM propagation. Keep the SSO login for the registry upload.

## Push the sandbox image <!-- image -->

Use [ECR’s Docker login](https://docs.aws.amazon.com/AmazonECR/latest/userguide/docker-push-ecr-image.html) and build from the root of your `rocky-byoc` clone. Confirm the registry hostname starts with your AWS account number.

```bash
ECR_URL=$(terraform -chdir="$LAB" output -raw ecr_repository_url)
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "${ECR_URL%%/*}"
docker buildx build --platform linux/amd64 -t "$ECR_URL:rocky-sandbox" --push ./sandbox-image
aws ecr describe-images --repository-name "${ECR_URL#*/}" --image-ids imageTag=rocky-sandbox --query 'imageDetails[].imageDigest'
```

**Pass** when a `sha256` digest appears. Renew SSO and repeat the Docker login if authorization expires.

## Connect AWS to Rocky <!-- connect -->

Open **Setup → Sandboxes → AWS**. Enable **Run reviews in sandboxes**. Using a private editor, copy the contents of `provider.json` into **Terraform config JSON (rocky_provider_config)** and the raw contents of `controller.secret` into **AWS credentials**. Leave image and manual overrides empty. Save only when ready to start the billable build.

**Verify the connection.** After saving, check that Setup shows the correct active provider. If the credentials are refused, correct the indicated account, region, permissions or token before retrying. The file check alone cannot prove access.

[Run the live sandbox check](test.md)

## Verify EC2, SSM and EBS <!-- verify -->

```bash
FILTER="Name=tag:rocky:workspace,Values=$ROCKY_WORKSPACE_ID"
aws ec2 describe-instances --filters "$FILTER" --query 'Reservations[].Instances[].[InstanceId,State.Name,PublicIpAddress]'
aws ssm describe-instance-information --query 'InstanceInformationList[].[InstanceId,PingStatus]'
aws ec2 describe-volumes --filters "$FILTER" --query 'Volumes[].[VolumeId,State,Encrypted]'
aws ec2 describe-snapshots --owner-ids self --filters "$FILTER" --query 'Snapshots[].[SnapshotId,State,Encrypted]'
```

Expect a private instance with no public IP, the matching SSM node Online during setup, encrypted storage and a completed base snapshot. After the check, terminated instance records may remain visible. Verify no live test instances or temporary volumes remain.

## Troubleshooting <!-- troubleshooting -->

For `UnauthorizedOperation` check whether the error occurred under your deploying role or the controller identity. For vCPU or capacity errors check the launch template’s zone and quotas. If SSM never comes online, inspect the EC2 system log, instance profile, NAT route and ECR pull permissions. Keep SSH closed.

## Clean up AWS <!-- teardown -->

Turn **Run reviews in sandboxes** off and save. Wait for jobs and cleanup to finish. In Rocky **Secrets → Stored secrets** (`/console/secrets`) verify the masked hint and delete only the test credential (default `aws_sandbox_credentials`). Keep your own CLI login for teardown. Terraform manages the foundation. Machines, disks and base snapshots created later by Rocky need separate verification.

Verify the workspace tags before deleting leftover test snapshots or unattached volumes in EC2. In [ECR](https://docs.aws.amazon.com/AmazonECR/latest/userguide/repository-delete.html), open only the repository printed by `ecr_repository_url` and remove its images including untagged layers or manifests. A nonempty repository can block destroy.

Check your signed-in account and the original `LAB` path again. Review the destroy plan, then run the interactive destroy and confirm only the dedicated test resources.

```bash
terraform -chdir="$LAB" plan -destroy
```

Proceed only when the proposed deletions match your disposable test resources.

```bash
terraform -chdir="$LAB" destroy
terraform -chdir="$LAB" state list
```

**Pass** when destroy succeeds, the state list is empty and the cloud console confirms the billable resources are gone. Check NAT gateways, Elastic IPs, ECR, EBS snapshots and controller access keys. The module schedules KMS key deletion with a 14-day window. Remove the temporary deployment assignment if created just for this test. Remove the private test files including state backups only after confirming cleanup. Remove the GitHub installation’s test repo access when finished.
