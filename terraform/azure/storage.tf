locals {
  resolved_acr_name = var.acr_name != "" ? var.acr_name : substr(replace("rocky${local.workspace_alnum}${substr(md5(data.azurerm_client_config.current.subscription_id), 0, 6)}", "/[^a-z0-9]/", ""), 0, 50)
}

# Private Azure Container Registry holding the Rocky sandbox image (sandbox-image/Dockerfile).
resource "azurerm_container_registry" "sandbox" {
  name                = local.resolved_acr_name
  resource_group_name = azurerm_resource_group.sandbox.name
  location            = azurerm_resource_group.sandbox.location
  sku                 = "Standard"
  admin_enabled       = false
  tags                = local.common_tags
}
