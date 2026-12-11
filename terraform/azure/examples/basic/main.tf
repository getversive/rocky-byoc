provider "azurerm" {
  features {}
}

variable "workspace_id" {
  type = string
}

variable "location" {
  type    = string
  default = "westus2"
}

variable "rocky_controller_principal_id" {
  type = string
}

module "rocky_azure_sandbox" {
  source = "../../"

  workspace_id                  = var.workspace_id
  location                      = var.location
  rocky_controller_principal_id = var.rocky_controller_principal_id
}

output "rocky_provider_config" {
  value = module.rocky_azure_sandbox.rocky_provider_config
}
