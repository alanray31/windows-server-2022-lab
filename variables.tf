variable "aws_region" {
  description = "US AWS region for the lab."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = contains(["us-east-1", "us-east-2", "us-west-1", "us-west-2"], var.aws_region)
    error_message = "Use a US region: us-east-1, us-east-2, us-west-1, or us-west-2."
  }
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
    condition     = can(cidrhost(var.vpc_cidr, 2)) && can(regex("^[0-9.]+/(1[6-9]|2[0-4])$", var.vpc_cidr))
    error_message = "vpc_cidr must be a valid IPv4 CIDR from /16 to /24."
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
  default     = "corp.internal"

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z][a-z0-9-]*[a-z0-9]$", var.domain_name))
    error_message = "Use a lowercase domain name with at least two parts, such as corp.internal."
  }

  # Windows Server 2022 DNS returned error 123 (invalid name) for .example zones.
  validation {
    condition     = !endswith(var.domain_name, ".example")
    error_message = "Windows DNS cannot create .example zones. Use a name such as corp.internal."
  }

  validation {
    condition     = length(var.domain_name) <= 64 && alltrue([for part in split(".", var.domain_name) : length(part) <= 63])
    error_message = "Use 64 characters or fewer in total, and 63 or fewer in each part."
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

variable "site_domain_name" {
  description = "Optional custom name for the public site, such as alerts.be-fierce.com. Its DNS record is managed where the domain lives."
  type        = string
  default     = null

  validation {
    condition     = var.site_domain_name == null || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.site_domain_name))
    error_message = "Use a lower-case host name, such as alerts.be-fierce.com."
  }
}

variable "site_certificate_arn" {
  description = "ACM certificate in us-east-1 that covers site_domain_name. Required when site_domain_name is set."
  type        = string
  default     = null

  validation {
    condition     = (var.site_certificate_arn == null) == (var.site_domain_name == null)
    error_message = "Set site_domain_name and site_certificate_arn together."
  }

  validation {
    condition     = var.site_certificate_arn == null || can(regex("^arn:aws:acm:us-east-1:[0-9]{12}:certificate/", var.site_certificate_arn))
    error_message = "CloudFront needs an ACM certificate in us-east-1."
  }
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
