output "rocky_provider_config" {
  description = "Pasteable configuration object for Rocky Settings -> Sandboxes (AWS BYOC provider)."
  value = {
    provider       = "aws"
    schema_version = 1
    workspace_id   = var.workspace_id
    region         = var.region
    account_id     = data.aws_caller_identity.current.account_id
    network = {
      vpc_id            = aws_vpc.sandbox.id
      subnet_id         = aws_subnet.sandbox_private.id
      security_group_id = aws_security_group.sandbox_vm.id
      availability_zone = local.az
    }
    compute = {
      launch_template_id   = aws_launch_template.sandbox.id
      instance_profile_arn = aws_iam_instance_profile.sandbox_vm.arn
      base_ami_id          = local.resolved_ami_id
      default_type         = var.default_instance_type
      exec_transport       = "ssm"
      data_device          = "/dev/nvme1n1"
    }
    storage = {
      kms_key_arn    = aws_kms_key.sandbox.arn
      ecr_repository = aws_ecr_repository.sandbox.repository_url
    }
    identity = {
      external_id   = var.workspace_id
      role_arn      = var.rocky_control_plane_principal_arn != "" ? aws_iam_role.rocky_control_plane[0].arn : null
      access_key_id = var.create_iam_access_key ? aws_iam_access_key.rocky_control_plane[0].id : null
      auth_mode     = var.rocky_control_plane_principal_arn != "" ? "assume_role" : "access_key"
    }
    tags = {
      "rocky:managed"   = "true"
      "rocky:workspace" = var.workspace_id
    }
  }
}

output "rocky_access_key_secret" {
  description = "Secret access key when create_iam_access_key = true. Store only in Rocky Settings -> Sandboxes."
  value       = var.create_iam_access_key ? aws_iam_access_key.rocky_control_plane[0].secret : null
  sensitive   = true
}

output "ecr_repository_url" {
  description = "Push the Rocky sandbox image (sandbox-image/Dockerfile) to this repository."
  value       = aws_ecr_repository.sandbox.repository_url
}
