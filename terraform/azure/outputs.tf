output "rocky_provider_config" {
  description = "Pasteable configuration object for Rocky Settings -> Sandboxes (Azure BYOC provider)."
  value = {
    provider        = "azure"
    schema_version  = 1
    workspace_id    = var.workspace_id
    subscription_id = data.azurerm_client_config.current.subscription_id
    tenant_id       = data.azurerm_client_config.current.tenant_id
    location        = var.location
    resource_group  = azurerm_resource_group.sandbox.name
    network = {
      vnet_id   = azurerm_virtual_network.sandbox.id
      subnet_id = azurerm_subnet.sandbox.id
      nsg_id    = azurerm_network_security_group.sandbox.id
    }
    compute = {
      default_vm_size      = var.default_vm_size
      vm_identity_id       = azurerm_user_assigned_identity.sandbox_vm.id
      base_image_reference = { publisher = "Canonical", offer = "ubuntu-24_04-lts", sku = "server", version = "latest" }
      exec_transport       = "azure_run_command"
      data_device          = "/dev/disk/azure/scsi1/lun0"
    }
    storage = {
      acr_login_server = azurerm_container_registry.sandbox.login_server
    }
    identity = {
      controller_principal_id = var.rocky_controller_principal_id != "" ? var.rocky_controller_principal_id : null
      role_definition_id      = azurerm_role_definition.rocky_controller.role_definition_resource_id
      auth_mode               = "service_principal_or_federated"
    }
    tags = local.common_tags
  }
}

output "acr_login_server" {
  description = "Push the Rocky sandbox image (sandbox-image/Dockerfile) to this Azure Container Registry."
  value       = azurerm_container_registry.sandbox.login_server
}
