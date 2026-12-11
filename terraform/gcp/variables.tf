variable "project_id" {
  description = "Google Cloud project ID dedicated to (or hosting) Rocky BYOC sandboxes."
  type        = string
}

variable "workspace_id" {
  description = "Rocky workspace identifier (e.g. t_abc123). Labels and IAM resource scopes bind to this workspace."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{3,48}$", var.workspace_id))
    error_message = "workspace_id must be 3-48 alphanumeric, underscore, or hyphen characters."
  }
}

variable "region" {
  description = "GCP region for the sandbox VPC, Cloud NAT, Artifact Registry, and KMS key."
  type        = string
  default     = "us-west1"
}

variable "zone" {
  description = "GCP zone where ephemeral Compute Engine sandbox VMs and golden Persistent Disks run."
  type        = string
  default     = "us-west1-b"
}

variable "name_prefix" {
  description = "Prefix applied to GCP resource names (lowercase letters, digits, hyphens)."
  type        = string
  default     = "rocky-sandbox"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,24}$", var.name_prefix))
    error_message = "name_prefix must start with a lowercase letter and be 3-25 lowercase alphanumeric or hyphen characters."
  }
}

variable "subnet_cidr" {
  description = "Private IPv4 CIDR block for the isolated Rocky sandbox subnet."
  type        = string
  default     = "10.215.0.0/20"
}

variable "default_machine_type" {
  description = "Default GCE machine type for sandbox runs."
  type        = string
  default     = "c3-standard-4"
}

variable "create_service_account_key" {
  description = "Create a downloadable JSON key for the scoped Rocky controller service account (set false if using Workload Identity Federation)."
  type        = bool
  default     = false
}

variable "labels" {
  description = "Additional GCP labels merged onto supported resources."
  type        = map(string)
  default     = {}
}
