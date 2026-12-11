# ---- 1. Minimal Managed Identity attached to ephemeral sandbox VMs ----
# Can ONLY pull the Rocky sandbox image from this Resource Group's ACR; zero Compute/Storage/RBAC rights.

resource "azurerm_user_assigned_identity" "sandbox_vm" {
  name                = "${var.name_prefix}-vm-id"
  location            = azurerm_resource_group.sandbox.location
  resource_group_name = azurerm_resource_group.sandbox.name
  tags                = local.common_tags
}

resource "azurerm_role_assignment" "sandbox_vm_acr_pull" {
  scope                = azurerm_container_registry.sandbox.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.sandbox_vm.principal_id
}

# ---- 2. Scoped Custom Azure RBAC Role for Rocky's control plane ----
# Strictly scoped to `azurerm_resource_group.sandbox.id` — cannot read or mutate anything else in the subscription.

resource "azurerm_role_definition" "rocky_controller" {
  name        = "Rocky Sandbox Controller (${var.workspace_id})"
  scope       = azurerm_resource_group.sandbox.id
  description = "Least-privilege role allowing Rocky to launch, snapshot, RunCommand-exec, and destroy sandbox VMs inside its dedicated Resource Group."

  permissions {
    actions = [
      "Microsoft.Resources/subscriptions/resourceGroups/read",
      "Microsoft.Compute/virtualMachines/read",
      "Microsoft.Compute/virtualMachines/write",
      "Microsoft.Compute/virtualMachines/delete",
      "Microsoft.Compute/virtualMachines/start/action",
      "Microsoft.Compute/virtualMachines/deallocate/action",
      "Microsoft.Compute/virtualMachines/powerOff/action",
      "Microsoft.Compute/virtualMachines/instanceView/read",
      "Microsoft.Compute/virtualMachines/runCommand/action",
      "Microsoft.Compute/virtualMachines/runCommands/*",
      "Microsoft.Compute/disks/read",
      "Microsoft.Compute/disks/write",
      "Microsoft.Compute/disks/delete",
      "Microsoft.Compute/snapshots/read",
      "Microsoft.Compute/snapshots/write",
      "Microsoft.Compute/snapshots/delete",
      "Microsoft.Network/networkInterfaces/read",
      "Microsoft.Network/networkInterfaces/write",
      "Microsoft.Network/networkInterfaces/delete",
      "Microsoft.Network/networkInterfaces/join/action",
      "Microsoft.Network/virtualNetworks/read",
      "Microsoft.Network/virtualNetworks/subnets/join/action",
      "Microsoft.Network/networkSecurityGroups/read",
      "Microsoft.Network/networkSecurityGroups/join/action",
      "Microsoft.ManagedIdentity/userAssignedIdentities/assign/action",
    ]
    not_actions = []
  }

  assignable_scopes = [azurerm_resource_group.sandbox.id]
}

resource "azurerm_role_assignment" "rocky_controller" {
  count              = var.rocky_controller_principal_id != "" ? 1 : 0
  scope              = azurerm_resource_group.sandbox.id
  role_definition_id = azurerm_role_definition.rocky_controller.role_definition_resource_id
  principal_id       = var.rocky_controller_principal_id
}
