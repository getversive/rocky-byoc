provider "aws" {
  region = var.region
}

variable "region" {
  type    = string
  default = "us-west-2"
}

variable "workspace_id" {
  type = string
}

variable "external_id" {
  type      = string
  sensitive = true
}

variable "rocky_control_plane_principal_arn" {
  type = string
}

module "rocky_aws_sandbox" {
  source = "../../"

  workspace_id                      = var.workspace_id
  region                            = var.region
  external_id                       = var.external_id
  rocky_control_plane_principal_arn = var.rocky_control_plane_principal_arn
  enable_ssm_vpc_endpoints          = true
}

output "rocky_provider_config" {
  value = module.rocky_aws_sandbox.rocky_provider_config
}
