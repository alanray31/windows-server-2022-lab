# Keeps the site's database disk separate, with its own Terraform state. Building or destroying
# the lab never creates, changes, or deletes this disk.
terraform {
  required_version = ">= 1.11, < 2.0"

  backend "s3" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = "Shasta-UCertify-Windows-Server-Lab-Data"
      ManagedBy = "Terraform"
    }
  }
}

variable "aws_region" {
  description = "US AWS region for the database. Use the same region as the lab."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = contains(["us-east-1", "us-east-2", "us-west-1", "us-west-2"], var.aws_region)
    error_message = "Use a US region: us-east-1, us-east-2, us-west-1, or us-west-2."
  }
}

variable "name_prefix" {
  description = "Prefix for AWS resource names. Use the same prefix as the lab."
  type        = string
  default     = "ucertify-ws22"
}

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

resource "aws_ebs_volume" "site" {
  availability_zone = data.aws_availability_zones.available.names[0]
  size              = 1
  type              = "gp3"
  encrypted         = true

  tags = {
    Name = "${var.name_prefix}-site-data"
  }

  lifecycle {
    # Terraform refuses any plan that would delete this disk.
    prevent_destroy = true

    # The disk cannot move to another zone, so the lab uses the disk's zone.
    ignore_changes = [availability_zone]
  }
}

output "volume_id" {
  description = "Database disk ID."
  value       = aws_ebs_volume.site.id
}

output "availability_zone" {
  description = "Zone that contains the database disk. The lab must use the same one."
  value       = aws_ebs_volume.site.availability_zone
}

output "region" {
  description = "AWS region that contains the database disk."
  value       = var.aws_region
}
