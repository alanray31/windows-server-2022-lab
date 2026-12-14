data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

# AWS keeps these public parameters set to its latest Windows Server 2022 images.
data "aws_ssm_parameter" "windows" {
  for_each = toset(["Full", "Core"])
  name     = "/aws/service/ami-windows-latest/Windows_Server-2022-English-${each.key}-Base"
}

locals {
  dns_resolver = cidrhost(var.vpc_cidr, 2)
}

resource "aws_instance" "dc" {
  ami                         = nonsensitive(data.aws_ssm_parameter.windows["Full"].value)
  instance_type               = var.domain_controller_instance_type
  subnet_id                   = aws_subnet.public.id
  private_ip                  = var.domain_controller_private_ip
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.servers.id]
  iam_instance_profile        = aws_iam_instance_profile.server["dc"].name

  user_data = templatefile("${path.module}/dc-bootstrap.ps1.tftpl", {
    domain_name      = var.domain_name
    dns_resolver     = local.dns_resolver
    netbios_name     = var.netbios_name
    parameter_prefix = local.parameter_prefix
    region           = var.aws_region
  })

  root_block_device {
    volume_size           = var.root_volume_size_gb
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tags = {
    Name = "${var.name_prefix}-dc01"
    Role = "DomainController"
  }

  # A new Windows image must not replace a server and erase its lab work.
  lifecycle {
    ignore_changes = [ami]

    precondition {
      condition     = local.ips_are_valid
      error_message = "Server addresses must be different, usable addresses inside subnet_cidr. AWS reserves the first four and the last."
    }
  }

  depends_on = [
    aws_iam_role_policy.server,
    aws_route_table_association.public,
    aws_ssm_parameter.password,
  ]
}

resource "aws_instance" "member" {
  count = var.create_member_server ? 1 : 0

  ami                         = nonsensitive(data.aws_ssm_parameter.windows[var.member_server_edition].value)
  instance_type               = var.member_server_instance_type
  subnet_id                   = aws_subnet.public.id
  private_ip                  = var.member_server_private_ip
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.servers.id]
  iam_instance_profile        = aws_iam_instance_profile.server["member"].name

  user_data = templatefile("${path.module}/member-bootstrap.ps1.tftpl", {
    domain_controller_ip = aws_instance.dc.private_ip
    domain_name          = var.domain_name
    netbios_name         = var.netbios_name
    parameter_prefix     = local.parameter_prefix
    region               = var.aws_region
  })

  root_block_device {
    volume_size           = var.root_volume_size_gb
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tags = {
    Name = "${var.name_prefix}-member01"
    Role = "DomainMember"
  }

  lifecycle {
    ignore_changes = [ami]
  }
}

locals {
  servers = merge(
    { dc = aws_instance.dc.id },
    var.create_member_server ? { member = aws_instance.member[0].id } : {},
    { for name in keys(local.site) : name => aws_instance.web[name].id },
  )

  # Servers the schedule starts and stops. Terraform leaves their power state alone, so a
  # build never undoes the schedule.
  scheduled_servers = var.schedule_enabled ? {
    for name, id in local.servers : name => id if name != "web" || var.schedule_web_server
  } : {}
}

# Stopping the servers ends their hourly charge. Their disks still cost money.
resource "aws_ec2_instance_state" "server" {
  for_each = { for name, id in local.servers : name => id if !contains(keys(local.scheduled_servers), name) }

  instance_id = each.value
  state       = var.power_state
}
