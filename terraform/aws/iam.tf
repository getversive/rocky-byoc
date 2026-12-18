# ---- 1. Minimal VM instance profile (attached to ephemeral sandbox EC2 instances) ----
# Only allows SSM agent communication (zero-SSH exec) and pulling the Rocky image from this workspace's ECR repo.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "sandbox_vm" {
  name               = "${var.name_prefix}-vm-${var.workspace_id}"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = local.common_tags
}

resource "aws_iam_role_policy_attachment" "sandbox_vm_ssm" {
  role       = aws_iam_role.sandbox_vm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "sandbox_vm_ecr" {
  statement {
    sid       = "GetEcrAuthToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PullRockySandboxImageOnly"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [aws_ecr_repository.sandbox.arn]
  }

  statement {
    sid       = "DecryptSandboxImage"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.sandbox.arn]
  }
}

resource "aws_iam_role_policy" "sandbox_vm_ecr" {
  name   = "${var.name_prefix}-vm-ecr-pull"
  role   = aws_iam_role.sandbox_vm.id
  policy = data.aws_iam_policy_document.sandbox_vm_ecr.json
}

resource "aws_iam_instance_profile" "sandbox_vm" {
  name = "${var.name_prefix}-vm-${var.workspace_id}"
  role = aws_iam_role.sandbox_vm.name
  tags = local.common_tags
}

# ---- 2. Scoped Rocky control-plane runtime policy ----
# Grants Rocky's Worker permission to launch, snapshot, SSM-exec, and destroy ONLY resources tagged
# with rocky:managed=true and rocky:workspace=<workspace_id>.

data "aws_iam_policy_document" "rocky_control_plane_policy" {
  statement {
    sid = "DescribeForHealthAndOrphanSweep"
    actions = [
      "ec2:DescribeInstances",
      "ec2:DescribeInstanceStatus",
      "ec2:DescribeVolumes",
      "ec2:DescribeSnapshots",
      "ec2:DescribeLaunchTemplates",
      "ec2:DescribeSubnets",
      "ec2:DescribeVpcs",
      "ec2:DescribeSecurityGroups",
      "ssm:DescribeInstanceInformation",
      "ssm:GetCommandInvocation",
    ]
    resources = ["*"]
  }

  statement {
    sid     = "LaunchRockyTaggedInstancesOnly"
    actions = ["ec2:RunInstances"]
    resources = [
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:volume/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/rocky:managed"
      values   = ["true"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/rocky:workspace"
      values   = [var.workspace_id]
    }
  }

  statement {
    sid     = "UseOnlyRockyLaunchTemplateAndNetwork"
    actions = ["ec2:RunInstances"]
    resources = [
      aws_launch_template.sandbox.arn,
      aws_subnet.sandbox_private.arn,
      aws_security_group.sandbox_vm.arn,
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:network-interface/*",
      "arn:aws:ec2:${var.region}::image/*",
    ]
  }

  statement {
    sid = "CreateRockyTaggedVolumesAndSnapshots"
    actions = [
      "ec2:CreateVolume",
      "ec2:CreateSnapshot",
    ]
    resources = [
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:volume/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:snapshot/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/rocky:managed"
      values   = ["true"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/rocky:workspace"
      values   = [var.workspace_id]
    }
  }

  statement {
    sid     = "TagOnlyDuringRockyCreation"
    actions = ["ec2:CreateTags"]
    resources = [
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:volume/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:snapshot/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["RunInstances", "CreateVolume", "CreateSnapshot"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/rocky:managed"
      values   = ["true"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/rocky:workspace"
      values   = [var.workspace_id]
    }
  }

  statement {
    sid = "ManageRockyTaggedResourcesOnly"
    actions = [
      "ec2:StartInstances",
      "ec2:StopInstances",
      "ec2:TerminateInstances",
      "ec2:AttachVolume",
      "ec2:DetachVolume",
      "ec2:DeleteVolume",
      "ec2:DeleteSnapshot",
    ]
    resources = [
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:volume/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:snapshot/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/rocky:managed"
      values   = ["true"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/rocky:workspace"
      values   = [var.workspace_id]
    }
  }

  statement {
    sid       = "PassOnlyRockySandboxVmRole"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.sandbox_vm.arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }

  statement {
    sid       = "UseRockyKmsKeyForEncryptedVolumes"
    actions   = ["kms:CreateGrant", "kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:GenerateDataKeyWithoutPlaintext", "kms:ReEncrypt*"]
    resources = [aws_kms_key.sandbox.arn]
  }

  statement {
    sid       = "SsmExecOnRockyInstancesOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/rocky:managed"
      values   = ["true"]
    }
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/rocky:workspace"
      values   = [var.workspace_id]
    }
  }

  statement {
    sid       = "SsmRunShellDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${var.region}::document/AWS-RunShellScript"]
  }
}

resource "aws_iam_policy" "rocky_control_plane" {
  name        = "${var.name_prefix}-control-plane-${var.workspace_id}"
  description = "Least-privilege policy scoping Rocky to its own tagged sandbox VMs and volumes"
  policy      = data.aws_iam_policy_document.rocky_control_plane_policy.json
  tags        = local.common_tags
}

# Recommended path: STS AssumeRole with ExternalId (no static long-lived AWS keys).
data "aws_iam_policy_document" "rocky_control_plane_trust" {
  count = var.rocky_control_plane_principal_arn != "" ? 1 : 0

  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = [var.rocky_control_plane_principal_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [var.workspace_id]
    }
  }
}

resource "aws_iam_role" "rocky_control_plane" {
  count              = var.rocky_control_plane_principal_arn != "" ? 1 : 0
  name               = "${var.name_prefix}-controller-${var.workspace_id}"
  assume_role_policy = data.aws_iam_policy_document.rocky_control_plane_trust[0].json
  tags               = local.common_tags
}

resource "aws_iam_role_policy_attachment" "rocky_control_plane" {
  count      = var.rocky_control_plane_principal_arn != "" ? 1 : 0
  role       = aws_iam_role.rocky_control_plane[0].name
  policy_arn = aws_iam_policy.rocky_control_plane.arn
}

# Optional fallback path when a workspace prefers a scoped IAM access key.
resource "aws_iam_user" "rocky_control_plane" {
  count = var.create_iam_access_key ? 1 : 0
  name  = "${var.name_prefix}-controller-${var.workspace_id}"
  tags  = local.common_tags
}

resource "aws_iam_user_policy_attachment" "rocky_control_plane" {
  count      = var.create_iam_access_key ? 1 : 0
  user       = aws_iam_user.rocky_control_plane[0].name
  policy_arn = aws_iam_policy.rocky_control_plane.arn
}

resource "aws_iam_access_key" "rocky_control_plane" {
  count = var.create_iam_access_key ? 1 : 0
  user  = aws_iam_user.rocky_control_plane[0].name
}
