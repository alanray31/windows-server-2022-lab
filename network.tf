locals {
  # Address checks use the first three octets, so the subnet must be a /24.
  subnet_start  = join(".", slice(split(".", cidrhost(var.subnet_cidr, 0)), 0, 3))
  server_ips    = concat([var.domain_controller_private_ip], var.create_member_server ? [var.member_server_private_ip] : [])
  usable_ips    = [for n in range(4, 255) : "${local.subnet_start}.${n}"]
  ips_are_valid = length(setsubtract(local.server_ips, local.usable_ips)) == 0 && length(distinct(local.server_ips)) == length(local.server_ips)
}

resource "aws_vpc" "lab" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.name_prefix}-vpc"
  }
}

# Removes every rule from the VPC's default security group. Nothing uses it.
resource "aws_default_security_group" "unused" {
  vpc_id = aws_vpc.lab.id
}

resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id

  tags = {
    Name = "${var.name_prefix}-igw"
  }
}

# The servers use public addresses for outbound access, which avoids the cost of a NAT
# gateway. The security group blocks inbound internet traffic by default.
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.lab.id
  cidr_block              = var.subnet_cidr
  availability_zone       = var.create_public_site ? data.aws_ebs_volume.site["web"].availability_zone : data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.name_prefix}-public-subnet"
  }

  lifecycle {
    precondition {
      condition     = cidrhost("${cidrhost(var.subnet_cidr, 0)}/${split("/", var.vpc_cidr)[1]}", 0) == cidrhost(var.vpc_cidr, 0)
      error_message = "subnet_cidr must be inside vpc_cidr."
    }
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }

  tags = {
    Name = "${var.name_prefix}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "servers" {
  name        = "${var.name_prefix}-servers"
  description = "Lab server access; RDP is allowed only from the configured admin CIDR."
  vpc_id      = aws_vpc.lab.id

  # AD DS, DNS, and domain join need many ports, so the lab servers can reach each other
  # on all of them. Only servers in this security group are included.
  ingress {
    description = "Lab server to lab server"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    self        = true
  }

  dynamic "ingress" {
    for_each = var.admin_cidr == null ? [] : [var.admin_cidr]

    content {
      description = "RDP from one approved address"
      protocol    = "tcp"
      from_port   = 3389
      to_port     = 3389
      cidr_blocks = [ingress.value]
    }
  }

  egress {
    description = "Outbound access for Windows updates and Systems Manager"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name_prefix}-servers-sg"
  }
}
