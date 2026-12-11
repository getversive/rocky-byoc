data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  az = data.aws_availability_zones.available.names[0]
  common_tags = merge(var.tags, {
    "rocky:managed"   = "true"
    "rocky:workspace" = var.workspace_id
    "ManagedBy"       = "terraform"
  })
}

resource "aws_vpc" "sandbox" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-vpc"
  })
}

resource "aws_internet_gateway" "nat" {
  vpc_id = aws_vpc.sandbox.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-igw"
  })
}

# Public subnet hosts only the NAT Gateway; zero sandbox VMs ever run here.
resource "aws_subnet" "nat_public" {
  vpc_id                  = aws_vpc.sandbox.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 4, 0)
  availability_zone       = local.az
  map_public_ip_on_launch = false

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-nat-public"
  })
}

# Private subnet where all ephemeral Rocky build, run, setup, and login VMs execute.
resource "aws_subnet" "sandbox_private" {
  vpc_id                  = aws_vpc.sandbox.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 2, 1)
  availability_zone       = local.az
  map_public_ip_on_launch = false

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-private"
  })
}

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-nat-eip"
  })
}

resource "aws_nat_gateway" "sandbox" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.nat_public.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-nat"
  })

  depends_on = [aws_internet_gateway.nat]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.sandbox.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.nat.id
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-rt-public"
  })
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.nat_public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.sandbox.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.sandbox.id
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-rt-private"
  })
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.sandbox_private.id
  route_table_id = aws_route_table.private.id
}

# Zero-ingress Security Group: no SSH, no inbound ports at all.
# Outbound is restricted to HTTPS (443) and HTTP (80) for package/registry pulls;
# per-host allowlisting is enforced inside each VM via rocky-sandbox netns proxy.
resource "aws_security_group" "sandbox_vm" {
  name        = "${var.name_prefix}-vm-sg"
  description = "Zero-ingress security group for ephemeral Rocky sandbox EC2 instances"
  vpc_id      = aws_vpc.sandbox.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-vm-sg"
  })
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.sandbox_vm.id
  description       = "Outbound HTTPS for Rocky worker API, GitHub, registries, and SSM"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "http" {
  security_group_id = aws_security_group.sandbox_vm.id
  description       = "Outbound HTTP for apt/package mirrors (allowlisted inside VM proxy)"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "dns_udp" {
  security_group_id = aws_security_group.sandbox_vm.id
  description       = "VPC DNS resolver"
  cidr_ipv4         = cidrhost(var.vpc_cidr, 2) == "" ? var.vpc_cidr : "${cidrhost(var.vpc_cidr, 2)}/32"
  from_port         = 53
  to_port           = 53
  ip_protocol       = "udp"
}

resource "aws_vpc_security_group_egress_rule" "dns_tcp" {
  security_group_id = aws_security_group.sandbox_vm.id
  description       = "VPC DNS resolver (TCP)"
  cidr_ipv4         = cidrhost(var.vpc_cidr, 2) == "" ? var.vpc_cidr : "${cidrhost(var.vpc_cidr, 2)}/32"
  from_port         = 53
  to_port           = 53
  ip_protocol       = "tcp"
}

# Optional private interface endpoints for AWS Systems Manager (zero-SSH exec channel).
resource "aws_security_group" "ssm_endpoints" {
  count       = var.enable_ssm_vpc_endpoints ? 1 : 0
  name        = "${var.name_prefix}-ssm-vpce-sg"
  description = "Allows sandbox VMs to talk to SSM interface endpoints over HTTPS"
  vpc_id      = aws_vpc.sandbox.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-ssm-vpce-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "ssm_from_sandbox" {
  count                        = var.enable_ssm_vpc_endpoints ? 1 : 0
  security_group_id            = aws_security_group.ssm_endpoints[0].id
  referenced_security_group_id = aws_security_group.sandbox_vm.id
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
}

resource "aws_vpc_endpoint" "ssm" {
  for_each = var.enable_ssm_vpc_endpoints ? toset(["ssm", "ssmmessages", "ec2messages"]) : toset([])

  vpc_id              = aws_vpc.sandbox.id
  service_name        = "com.amazonaws.${var.region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.sandbox_private.id]
  security_group_ids  = [aws_security_group.ssm_endpoints[0].id]

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-vpce-${each.value}"
  })
}
