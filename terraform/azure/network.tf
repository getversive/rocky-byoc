data "azurerm_client_config" "current" {}

locals {
  workspace_slug  = lower(replace(var.workspace_id, "_", "-"))
  workspace_alnum = lower(replace(var.workspace_id, "/[^a-zA-Z0-9]/", ""))
  common_tags = merge(var.tags, {
    "rocky:managed"   = "true"
    "rocky:workspace" = var.workspace_id
    "ManagedBy"       = "terraform"
  })
}

# Dedicated Resource Group acts as Azure's hard RBAC blast-radius boundary for Rocky.
resource "azurerm_resource_group" "sandbox" {
  name     = "rg-${var.name_prefix}-${local.workspace_slug}"
  location = var.location
  tags     = local.common_tags
}

resource "azurerm_virtual_network" "sandbox" {
  name                = "${var.name_prefix}-vnet"
  location            = azurerm_resource_group.sandbox.location
  resource_group_name = azurerm_resource_group.sandbox.name
  address_space       = [var.vnet_cidr]
  tags                = local.common_tags
}

resource "azurerm_subnet" "sandbox" {
  name                 = "${var.name_prefix}-subnet"
  resource_group_name  = azurerm_resource_group.sandbox.name
  virtual_network_name = azurerm_virtual_network.sandbox.name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 2, 0)]
}

resource "azurerm_public_ip" "nat" {
  name                = "${var.name_prefix}-nat-pip"
  location            = azurerm_resource_group.sandbox.location
  resource_group_name = azurerm_resource_group.sandbox.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.common_tags
}

resource "azurerm_nat_gateway" "sandbox" {
  name                    = "${var.name_prefix}-nat"
  location                = azurerm_resource_group.sandbox.location
  resource_group_name     = azurerm_resource_group.sandbox.name
  sku_name                = "Standard"
  idle_timeout_in_minutes = 10
  tags                    = local.common_tags
}

resource "azurerm_nat_gateway_public_ip_association" "sandbox" {
  nat_gateway_id       = azurerm_nat_gateway.sandbox.id
  public_ip_address_id = azurerm_public_ip.nat.id
}

resource "azurerm_subnet_nat_gateway_association" "sandbox" {
  subnet_id      = azurerm_subnet.sandbox.id
  nat_gateway_id = azurerm_nat_gateway.sandbox.id
}

# Zero-ingress NSG: blocks every inbound packet (including SSH and VNet lateral traffic)
# and restricts outbound to HTTPS/HTTP; per-host allowlisting runs inside each VM.
resource "azurerm_network_security_group" "sandbox" {
  name                = "${var.name_prefix}-nsg"
  location            = azurerm_resource_group.sandbox.location
  resource_group_name = azurerm_resource_group.sandbox.name
  tags                = local.common_tags

  security_rule {
    name                       = "DenyAllInbound"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "AllowHttpsOutbound"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "*"
    destination_address_prefix = "Internet"
  }

  security_rule {
    name                       = "AllowHttpOutbound"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "*"
    destination_address_prefix = "Internet"
  }

  security_rule {
    name                       = "DenyVnetLateralOutbound"
    priority                   = 900
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "VirtualNetwork"
  }

  security_rule {
    name                       = "DenyAllOtherOutbound"
    priority                   = 1000
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "sandbox" {
  subnet_id                 = azurerm_subnet.sandbox.id
  network_security_group_id = azurerm_network_security_group.sandbox.id
}
