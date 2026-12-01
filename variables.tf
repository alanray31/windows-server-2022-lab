variable "aws_region" {
  description = "AWS region for the lab."
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix for AWS resource names."
  type        = string
  default     = "ucertify-ws22"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,29}$", var.name_prefix)) && !can(regex("^(aws|ssm)", var.name_prefix))
    error_message = "Use 3-30 lowercase letters, numbers, or hyphens, starting with a letter. AWS reserves names that start with aws or ssm."
  }
}

variable "vpc_cidr" {
  description = "CIDR block for the lab VPC."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 2))
    error_message = "vpc_cidr must be a valid IPv4 CIDR."
  }
}

variable "subnet_cidr" {
  description = "CIDR block for the public lab subnet. It must be a /24 inside vpc_cidr."
  type        = string
  default     = "10.20.1.0/24"

  validation {
    condition     = can(cidrhost(var.subnet_cidr, 0)) && endswith(var.subnet_cidr, "/24")
    error_message = "subnet_cidr must be a valid IPv4 /24."
  }
}

variable "domain_controller_private_ip" {
  description = "Private IPv4 address assigned to the domain controller."
  type        = string
  default     = "10.20.1.10"
}

variable "member_server_private_ip" {
  description = "Private IPv4 address assigned to the optional member server."
  type        = string
  default     = "10.20.1.20"
}

variable "domain_name" {
  description = "DNS name for the new AD forest."
  type        = string
  default     = "corp.example"

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z][a-z0-9-]*[a-z0-9]$", var.domain_name))
    error_message = "Use a lowercase domain name with at least two parts, such as corp.example."
  }
}

variable "netbios_name" {
  description = "NetBIOS name for the AD domain."
  type        = string
  default     = "CORP"

  validation {
    condition     = can(regex("^[A-Z][A-Z0-9-]{0,14}$", var.netbios_name))
    error_message = "Use 1-15 uppercase letters, numbers, or hyphens, starting with a letter."
  }
}

variable "admin_cidr" {
  description = "Your public IPv4 address followed by /32, to allow direct RDP. Leave null to keep inbound RDP closed."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.admin_cidr == null || (can(cidrhost(var.admin_cidr, 0)) && can(regex("^[0-9.]+/32$", var.admin_cidr)))
    error_message = "admin_cidr must be one IPv4 address ending in /32, such as 203.0.113.25/32."
  }
}

variable "create_member_server" {
  description = "Create a second Windows server that joins the new domain."
  type        = bool
  default     = true
}

variable "member_server_edition" {
  description = "Windows edition for the member server: Full (with a desktop) or Core."
  type        = string
  default     = "Full"

  validation {
    condition     = contains(["Full", "Core"], var.member_server_edition)
    error_message = "Use Full or Core."
  }
}

variable "create_public_site" {
  description = "Create the public PHP site on its own IIS server."
  type        = bool
  default     = true
}

variable "web_server_instance_type" {
  description = "EC2 instance type for the public web server."
  type        = string
  default     = "t3.medium"
}

variable "power_state" {
  description = "Whether the servers are running or stopped."
  type        = string
  default     = "running"

  validation {
    condition     = contains(["running", "stopped"], var.power_state)
    error_message = "Use running or stopped."
  }
}

variable "domain_controller_instance_type" {
  description = "EC2 instance type for the domain controller."
  type        = string
  default     = "t3.large"
}

variable "member_server_instance_type" {
  description = "EC2 instance type for the member server."
  type        = string
  default     = "t3.medium"
}
