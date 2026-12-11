provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

variable "project_id" {
  type = string
}

variable "workspace_id" {
  type = string
}

variable "region" {
  type    = string
  default = "us-west1"
}

variable "zone" {
  type    = string
  default = "us-west1-b"
}

module "rocky_gcp_sandbox" {
  source = "../../"

  project_id                 = var.project_id
  workspace_id               = var.workspace_id
  region                     = var.region
  zone                       = var.zone
  create_service_account_key = false
}

output "rocky_provider_config" {
  value = module.rocky_gcp_sandbox.rocky_provider_config
}
