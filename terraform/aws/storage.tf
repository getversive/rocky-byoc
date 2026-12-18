data "aws_caller_identity" "current" {}

data "aws_ami" "ubuntu_2404" {
  count       = var.base_ami_id == "" ? 1 : 0
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  resolved_ami_id = var.base_ami_id != "" ? var.base_ami_id : data.aws_ami.ubuntu_2404[0].id
}

# Customer-managed KMS key encrypting golden EBS snapshots, run volumes, and ECR sandbox images.
resource "aws_kms_key" "sandbox" {
  description             = "Rocky BYOC sandbox EBS snapshots and ECR image encryption (${var.workspace_id})"
  deletion_window_in_days = 14
  enable_key_rotation     = true

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-kms"
  })
}

resource "aws_kms_alias" "sandbox" {
  name          = "alias/${var.name_prefix}-${var.workspace_id}"
  target_key_id = aws_kms_key.sandbox.key_id
}

# Private ECR repository storing the workspace's Rocky sandbox container image (sandbox-image/Dockerfile).
resource "aws_ecr_repository" "sandbox" {
  name                 = "${var.name_prefix}-${var.workspace_id}"
  image_tag_mutability = "MUTABLE"

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.sandbox.arn
  }

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-ecr"
  })
}

resource "aws_ecr_lifecycle_policy" "sandbox" {
  repository = aws_ecr_repository.sandbox.name
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged sandbox images after 7 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}

# Launch Template enforcing IMDSv2 + hop limit 1 (blocks container access to EC2 instance metadata),
# KMS encryption, private subnet placement, and mandatory Rocky ownership tags.
resource "aws_launch_template" "sandbox" {
  name_prefix   = "${var.name_prefix}-lt-"
  description   = "Hardened launch template for ephemeral Rocky BYOC sandbox VMs"
  image_id      = local.resolved_ami_id
  instance_type = var.default_instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.sandbox_vm.arn
  }

  network_interfaces {
    associate_public_ip_address = false
    delete_on_termination       = true
    subnet_id                   = aws_subnet.sandbox_private.id
    security_groups             = [aws_security_group.sandbox_vm.id]
  }

  # CRITICAL: hop limit = 1 ensures processes inside the Docker sandbox container cannot reach 169.254.169.254.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_type           = "gp3"
      volume_size           = 30
      encrypted             = true
      kms_key_id            = aws_kms_key.sandbox.arn
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = local.common_tags
  }

  tag_specifications {
    resource_type = "volume"
    tags          = local.common_tags
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-lt"
  })
}
