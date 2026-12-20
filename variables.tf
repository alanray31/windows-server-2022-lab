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
  description = "EC2 instance type for the public web server. A small site runs on 2 GB; use t3a.medium if it is slow."
  type        = string
  default     = "t3a.small"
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
  description = "EC2 instance type for the domain controller. A lab domain needs about 4 GB."
  type        = string
  default     = "t3a.medium"
}

variable "member_server_instance_type" {
  description = "EC2 instance type for the member server."
  type        = string
  default     = "t3a.medium"
}

variable "root_volume_size_gb" {
  description = "Size of each server's Windows disk, in GB. Windows Server 2022 needs at least 30. A smaller size takes effect only when a server is rebuilt, because AWS cannot shrink a disk."
  type        = number
  default     = 40

  validation {
    condition     = var.root_volume_size_gb >= 30 && var.root_volume_size_gb <= 200 && floor(var.root_volume_size_gb) == var.root_volume_size_gb
    error_message = "Use a whole number of GB from 30 to 200."
  }
}

variable "schedule_enabled" {
  description = "Start and stop the domain servers on a schedule, so they run only during study hours. The public web server is left alone unless schedule_web_server is true."
  type        = bool
  default     = true
}

variable "schedule_timezone" {
  description = "Time zone for the schedule."
  type        = string
  default     = "America/Boise"
}

variable "schedule_start" {
  description = "When to start the scheduled servers, as an EventBridge Scheduler cron: minutes hours day-of-month month day-of-week year."
  type        = string
  default     = "cron(0 7 ? * MON-FRI *)"

  validation {
    condition     = can(regex("^cron\\(\\S+ \\S+ \\S+ \\S+ \\S+ \\S+\\)$", var.schedule_start))
    error_message = "Use an EventBridge Scheduler cron, such as cron(0 7 ? * MON-FRI *)."
  }
}

variable "schedule_stop" {
  description = "When to stop the scheduled servers. Runs every night, so a server you start by hand is stopped too."
  type        = string
  default     = "cron(0 22 ? * * *)"

  validation {
    condition     = can(regex("^cron\\(\\S+ \\S+ \\S+ \\S+ \\S+ \\S+\\)$", var.schedule_stop))
    error_message = "Use an EventBridge Scheduler cron, such as cron(0 22 ? * * *)."
  }
}

variable "schedule_web_server" {
  description = "Also start and stop the public web server on the schedule. The public site is offline while it is stopped."
  type        = bool
  default     = false
}

variable "cis64_domain_name" {
  description = "Name for the CIS 64 Final subsite on WEB01 (cis64.tf). Set to null to leave it out."
  type        = string
  default     = "cis64.keytouch.me"
}

variable "cis64_origin_name" {
  description = "Name CloudFront uses to reach WEB01 over HTTPS for the CIS 64 subsite. Must be in cis64_zone_name."
  type        = string
  default     = "cis64-origin.keytouch.me"
}

variable "cis64_zone_name" {
  description = "Route 53 hosted zone that holds the CIS 64 names."
  type        = string
  default     = "keytouch.me"
}

variable "cis64_mail_domain" {
  description = "SES identity WEB01 may send the subsite's setup emails from."
  type        = string
  default     = "be-fierce.com"
}

variable "cis64_mail_from" {
  description = "The only From address WEB01 may use for the subsite's setup emails."
  type        = string
  default     = "alerts@be-fierce.com"
}
