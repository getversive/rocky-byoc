variable "workspace_id" {
  description = "Rocky workspace identifier (e.g. t_abc123). All sandbox resources are tagged and IAM-scoped to this workspace."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{3,48}$", var.workspace_id))
    error_message = "workspace_id must be 3-48 alphanumeric, underscore, or hyphen characters."
  }
}

variable "region" {
  description = "AWS region where Rocky ephemeral sandbox VMs and golden EBS snapshots live."
  type        = string
  default     = "us-west-2"
}

variable "name_prefix" {
  description = "Prefix applied to AWS resource names."
  type        = string
  default     = "rocky-sandbox"

  validation {
    condition     = can(regex("^[a-z0-9-]{3,28}$", var.name_prefix))
    error_message = "name_prefix must be 3-28 lowercase alphanumeric or hyphen characters."
  }
}

variable "vpc_cidr" {
  description = "Dedicated /20 CIDR block for the isolated Rocky sandbox VPC."
  type        = string
  default     = "10.214.0.0/20"
}

variable "rocky_control_plane_principal_arn" {
  description = "AWS IAM ARN of Rocky's control plane allowed to assume the scoped runtime role (recommended BYOC auth)."
  type        = string
  default     = ""
}

variable "external_id" {
  description = "Unique ExternalId provided by Rocky Settings -> Sandboxes to prevent confused-deputy role assumption (required when rocky_control_plane_principal_arn is set)."
  type        = string
  default     = ""
  sensitive   = true

  validation {
    condition     = var.rocky_control_plane_principal_arn == "" || length(var.external_id) >= 16
    error_message = "external_id must be at least 16 characters when rocky_control_plane_principal_arn is set."
  }
}

variable "create_iam_access_key" {
  description = "Optional: create a scoped IAM user and access key instead of (or alongside) STS AssumeRole. Keep false when using AssumeRole."
  type        = bool
  default     = false
}

variable "default_instance_type" {
  description = "Default EC2 instance type for Rocky sandbox runs (overridden per profile via Launch Template overrides)."
  type        = string
  default     = "c7i.xlarge"
}

variable "base_ami_id" {
  description = "Optional Ubuntu 24.04 AMI ID for sandbox VMs. When empty, resolves the latest official Canonical Ubuntu 24.04 LTS AMI in the region."
  type        = string
  default     = ""
}

variable "enable_ssm_vpc_endpoints" {
  description = "Create private VPC interface endpoints for AWS Systems Manager (SSM) to keep exec traffic off the public internet."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags merged onto every AWS resource created by this module."
  type        = map(string)
  default     = {}
}
