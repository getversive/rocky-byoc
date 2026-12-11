# AWS EC2 + EBS + SSM — BYOC Setup & Testing Guide

Live web guide: [`https://rocky.getversive.com/docs/byoc/aws`](https://rocky.getversive.com/docs/byoc/aws)  
Terraform module: [`infra/terraform/aws`](../../infra/terraform/aws)

## 1. Prerequisites

- `terraform >= 1.6`, `aws` CLI authenticated to your target AWS account, `docker` with `buildx`, and `jq`.
- Your Rocky workspace ID (e.g. `t_abc123...`). Every EC2 instance, root volume, data volume, and snapshot is tagged `rocky:managed=true` and `rocky:workspace=<workspace_id>`.

## 2. Deploy the Terraform Landing Zone

```hcl
terraform {
  required_version = ">= 1.6.0"
}

provider "aws" {
  region = "us-west-2"
}

module "rocky_sandbox" {
  # Or use a local clone path: source = "/path/to/rocky/infra/terraform/aws"
  source = "git::https://github.com/getversive/rocky.git//infra/terraform/aws?ref=main"

  workspace_id          = "t_your_workspace_id"
  region                = "us-west-2"
  default_instance_type = "c7i.xlarge"
  create_iam_access_key = true

  # Optional cross-account STS AssumeRole instead of static keys:
  # create_iam_access_key             = false
  # rocky_control_plane_principal_arn = "arn:aws:iam::<rocky-account>:role/rocky-broker"
  # external_id                       = "rocky-ext-at-least-16-chars"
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
```

```bash
terraform init
terraform apply
```

## 3. Build & Push the Sandbox Image to ECR

```bash
export ECR_URL=$(terraform output -raw ecr_repository_url)
export AWS_REGION=$(terraform output -json rocky_provider_config | jq -r '.region')

aws ecr get-login-password --region "$AWS_REGION" | \
  docker login --username AWS --password-stdin "${ECR_URL%%/*}"

# Run from the Rocky repo root:
docker buildx build --platform linux/amd64 \
  -f infra/fly/Dockerfile \
  -t "$ECR_URL:rocky-sandbox" \
  --push .
```

## 4. Connect in Rocky Setup

```bash
terraform output -json rocky_provider_config
terraform output -raw rocky_access_key_secret
```

1. Open `/console/setup?sandbox_provider=aws#sandboxes` (AWS EC2 tab).
2. Check **Run reviews in sandboxes**.
3. Paste `rocky_provider_config` into **Terraform config JSON** and `rocky_access_key_secret` into **AWS credentials**.
4. Click **Save**. Rocky validates region and subnet access live via `ec2:DescribeSubnets` before saving and starts your golden image build.

## 5. Test & Verify in AWS

```bash
# Watch Rocky-tagged EC2 instances
aws ec2 describe-instances --region "$AWS_REGION" \
  --filters "Name=tag:rocky:managed,Values=true" \
  --query 'Reservations[].Instances[].[InstanceId,State.Name,InstanceType,Tags[?Key==`rocky:role`].Value|[0]]' \
  --output table

# Confirm encrypted golden EBS snapshot after build seals
aws ec2 describe-snapshots --region "$AWS_REGION" --owner-ids self \
  --filters "Name=tag:rocky:managed,Values=true" \
  --query 'Snapshots[].[SnapshotId,VolumeId,State,Encrypted,StartTime]' \
  --output table
```

Click **Check the sandbox** in Setup → Sandboxes to clone from the golden snapshot, verify `stack_up` and your app URL, and confirm zero `running` instances remain afterward.

## 6. Clean Teardown

Turn sandboxes **Off** in Setup → Sandboxes, then run `terraform destroy`.
