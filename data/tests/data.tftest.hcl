# Uses a mock AWS provider, so these tests need no AWS account and create nothing.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b"] }
  }
}

run "disk_is_small_and_encrypted" {
  command = plan

  assert {
    condition     = aws_ebs_volume.site.encrypted && aws_ebs_volume.site.size == 1 && aws_ebs_volume.site.tags.Name == "ucertify-ws22-site-data"
    error_message = "The database needs a 1 GB encrypted disk with the name the lab looks for."
  }
}

run "rejects_regions_outside_the_us" {
  command = plan

  variables {
    aws_region = "ca-central-1"
  }

  expect_failures = [var.aws_region]
}
