terraform {
  required_version = ">= 1.11, < 2.0"

  backend "s3" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "Shasta-UCertify-Windows-Server-Lab"
      ManagedBy   = "Terraform"
      Environment = "Learning"
    }
  }
}
