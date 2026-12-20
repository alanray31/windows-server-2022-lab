# A public PHP site on its own IIS server. It is not in the domain, cannot reach the domain
# servers, and cannot read any lab passwords. Visitors use CloudFront's HTTPS address.
locals {
  site = var.create_public_site ? { web = true } : {}

  # From https://windows.php.net/downloads/releases/releases.json. Update both values together.
  php_version = "8.5.13"
  php_sha256  = "4ae6c72bc0ca4f6b8f3e9b107874bae0135699f3aabe6c26a1f6103d040eea97"

  # Compressed together to keep the startup script under its size limit.
  site_files = base64gzip(jsonencode({
    for name in ["public/index.php", "public/style.css", "public/web.config", "app/lib.php", "app/moderate.php", "setup/data-disk.ps1"] :
    name => file("${path.module}/site/${name}")
  }))

  web_user_data = templatefile("${path.module}/web-bootstrap.ps1.tftpl", {
    data_volume_id = var.create_public_site ? data.aws_ebs_volume.site["web"].id : ""
    files          = local.site_files
    php_sha256     = local.php_sha256
    php_url        = "https://windows.php.net/downloads/releases/archives/php-${local.php_version}-nts-Win32-vs17-x64.zip"
  })
}

# Created separately by "scripts/lab.sh data-build". This only looks it up, so building or
# destroying the lab cannot delete it.
data "aws_ebs_volume" "site" {
  for_each = local.site

  filter {
    name   = "tag:Name"
    values = ["${var.name_prefix}-site-data"]
  }

  filter {
    name   = "tag:Project"
    values = ["Shasta-UCertify-Windows-Server-Lab-Data"]
  }
}

data "aws_ec2_managed_prefix_list" "cloudfront" {
  for_each = local.site
  name     = "com.amazonaws.global.cloudfront.origin-facing"
}

data "aws_cloudfront_cache_policy" "none" {
  for_each = local.site
  name     = "Managed-CachingDisabled"
}

# This includes CloudFront-Viewer-Address, which the site uses to limit posts.
data "aws_cloudfront_origin_request_policy" "visitor" {
  for_each = local.site
  name     = "Managed-AllViewerAndCloudFrontHeaders-2022-06"
}

data "aws_cloudfront_response_headers_policy" "security" {
  for_each = local.site
  name     = "Managed-SecurityHeadersPolicy"
}

resource "aws_security_group" "web" {
  for_each = local.site

  name        = "${var.name_prefix}-web"
  description = "Public site. Only CloudFront can connect."
  vpc_id      = aws_vpc.lab.id

  ingress {
    description     = "HTTP from CloudFront"
    protocol        = "tcp"
    from_port       = 80
    to_port         = 80
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.cloudfront[each.key].id]
  }

  # CIS 64 subsite (cis64.tf): CloudFront reaches IIS over HTTPS.
  dynamic "ingress" {
    for_each = var.cis64_domain_name == null ? [] : [1]
    content {
      description     = "HTTPS from CloudFront (CIS 64 subsite)"
      protocol        = "tcp"
      from_port       = 443
      to_port         = 443
      prefix_list_ids = [data.aws_ec2_managed_prefix_list.cloudfront[each.key].id]
    }
  }

  egress {
    description = "Outbound access for setup, Windows updates and Systems Manager"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name_prefix}-web-sg"
  }
}

resource "aws_instance" "web" {
  for_each = local.site

  ami                    = nonsensitive(data.aws_ssm_parameter.windows["Full"].value)
  instance_type          = var.web_server_instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.web[each.key].id]
  iam_instance_profile   = aws_iam_instance_profile.server["web"].name

  # Setup needs internet access before the fixed address is attached.
  associate_public_ip_address = true

  # Changing the site or its setup replaces this server. The separate database is kept.
  user_data                   = local.web_user_data
  user_data_replace_on_change = true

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
    Name = "${var.name_prefix}-web01"
    Role = "PublicWebsite"
  }

  lifecycle {
    ignore_changes = [ami, associate_public_ip_address]

    precondition {
      condition     = length(local.web_user_data) < 16384
      error_message = "The web server's startup script must be under 16 KB. Make the site files smaller."
    }
  }

  depends_on = [
    aws_iam_role_policy.server,
    aws_route_table_association.public,
  ]
}

# Connects the disk. Before disconnecting it, Terraform stops the server so Windows can
# finish saving.
resource "aws_volume_attachment" "site" {
  for_each = local.site

  device_name                    = "xvdf"
  instance_id                    = aws_instance.web[each.key].id
  volume_id                      = data.aws_ebs_volume.site[each.key].id
  stop_instance_before_detaching = true
}

# A fixed address, so CloudFront can still reach the server after it stops and starts.
resource "aws_eip" "web" {
  for_each = local.site

  domain   = "vpc"
  instance = aws_instance.web[each.key].id

  tags = {
    Name = "${var.name_prefix}-web-ip"
  }

  depends_on = [aws_internet_gateway.lab]
}

resource "aws_cloudfront_distribution" "site" {
  for_each = local.site

  comment         = "${var.name_prefix} student site"
  enabled         = true
  http_version    = "http2and3"
  is_ipv6_enabled = true
  price_class     = "PriceClass_100"
  aliases         = var.site_domain_name == null ? [] : [var.site_domain_name]

  origin {
    origin_id   = "iis"
    domain_name = aws_eip.web[each.key].public_dns

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # Nothing is cached because pages include votes and security tokens. CloudFront accepts
  # POST only when every method is allowed. IIS blocks the methods the site does not use.
  default_cache_behavior {
    target_origin_id           = "iis"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.none[each.key].id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.visitor[each.key].id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security[each.key].id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # With a custom name, the certificate must be in us-east-1 and cover that name.
  viewer_certificate {
    cloudfront_default_certificate = var.site_domain_name == null
    acm_certificate_arn            = var.site_certificate_arn
    ssl_support_method             = var.site_domain_name == null ? null : "sni-only"
    minimum_protocol_version       = var.site_domain_name == null ? "TLSv1" : "TLSv1.2_2021"
  }
}

output "site_url" {
  description = "Public site address, or null if the site is turned off. It stops working when the lab is destroyed."
  value       = one([for d in aws_cloudfront_distribution.site : "https://${coalesce(var.site_domain_name, d.domain_name)}"])
}

output "connect_to_web" {
  description = "Open PowerShell on the web server to review messages."
  value       = one([for i in aws_instance.web : "aws ssm start-session --region ${var.aws_region} --target ${i.id}"])
}
