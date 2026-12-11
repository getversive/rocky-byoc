variable "workspace_id" {
  description = "Rocky workspace identifier (e.g. t_abc123). Resources are tagged and isolated in a dedicated Resource Group."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{3,48}$", var.workspace_id))
    error_message = "workspace_id must be 3-48 alphanumeric, underscore, or hyphen characters."
  }
}

variable "location" {
  description = "Azure region where Rocky ephemeral sandbox VMs and golden Managed Disk snapshots run."
  type        = string
  default     = "westus2"
}

variable "name_prefix" {
  description = "Prefix applied to Azure resource names."
  type        = string
  default     = "rocky-sandbox"

  validation {
    condition     = can(regex("^[a-z0-9-]{3,24}$", var.name_prefix))
    error_message = "name_prefix must be 3-24 lowercase alphanumeric or hyphen characters."
  }
}

variable "vnet_cidr" {
  description = "Address space for the isolated Rocky sandbox Virtual Network."
  type        = string
  default     = "10.216.0.0/20"
}

variable "default_vm_size" {
  description = "Default Azure VM SKU for sandbox runs."
  type        = string
  default     = "Standard_D4s_v5"
}

variable "rocky_controller_principal_id" {
  description = "Entra ID Object ID of the Service Principal or Federated Identity that Rocky's Worker uses to manage VMs in this Resource Group."
  type        = string
  default     = ""
}

variable "acr_name" {
  description = "Globally unique alphanumeric Azure Container Registry name (5-50 lowercase letters/digits). Leave blank to auto-derive from prefix and workspace_id."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Additional Azure tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}
