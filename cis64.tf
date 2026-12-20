# CIS 64 Final subsite at https://cis64.keytouch.me (Alan Fleming, Shasta College CIS 64).
# Runs on WEB01 under /cis64/. Its own CloudFront serves only /cis64/ and sends "/" there.
# CloudFront reaches WEB01 over HTTPS (TLS 1.2) at cis64-origin.keytouch.me, using a Let's
# Encrypt certificate that win-acme on WEB01 gets and renews through a DNS check. The site
# files, MariaDB and that certificate are installed by keytouch.me's
# cis64/server/deploy-web01.ps1 through Run Command, so this file never changes WEB01's
# startup script and never replaces the server.
locals {
  cis64 = var.create_public_site && var.cis64_domain_name != null ? { web = true } : {}
}

data "aws_route53_zone" "cis64" {
  for_each     = local.cis64
  name         = var.cis64_zone_name
  private_zone = false
}

data "aws_cloudfront_origin_request_policy" "cis64" {
  for_each = local.cis64
  name     = "Managed-AllViewerExceptHostHeader"
}

# The name CloudFront connects to. It points at WEB01's fixed address and matches the
# certificate on IIS.
resource "aws_route53_record" "cis64_origin" {
  for_each = local.cis64

  zone_id = data.aws_route53_zone.cis64[each.key].zone_id
  name    = var.cis64_origin_name
  type    = "A"
  ttl     = 300
  records = [aws_eip.web[each.key].public_ip]
}

# HTTPS from CloudFront to IIS, in its own group: the CloudFront address list counts as about 55
# rules, and a group holds 60, so it cannot share aws_security_group.web with the port 80 rule.
resource "aws_security_group" "cis64_https" {
  for_each = local.cis64

  name        = "${var.name_prefix}-web-cis64-https"
  description = "CIS 64 subsite. Only CloudFront can connect, on 443."
  vpc_id      = aws_vpc.lab.id

  ingress {
    description     = "HTTPS from CloudFront (CIS 64 subsite)"
    protocol        = "tcp"
    from_port       = 443
    to_port         = 443
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.cloudfront[each.key].id]
  }

  tags = {
    Name = "${var.name_prefix}-web-cis64-https-sg"
  }
}

# WEB01 may change only the one TXT record Let's Encrypt checks for its certificate, and may
# send email only as alerts@be-fierce.com (the subsite's setup links).
resource "aws_iam_role_policy" "cis64" {
  for_each = local.cis64

  name = "cis64-certificate-and-setup-mail"
  role = aws_iam_role.server["web"].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "CertificateDnsCheck"
        Effect   = "Allow"
        Action   = "route53:ChangeResourceRecordSets"
        Resource = data.aws_route53_zone.cis64[each.key].arn
        Condition = {
          "ForAllValues:StringEquals" = {
            "route53:ChangeResourceRecordSetsNormalizedRecordNames" = ["_acme-challenge.${var.cis64_origin_name}"]
            "route53:ChangeResourceRecordSetsRecordTypes"           = ["TXT"]
          }
        }
      },
      {
        Sid      = "CertificateDnsRead"
        Effect   = "Allow"
        Action   = ["route53:ListResourceRecordSets", "route53:GetHostedZone"]
        Resource = data.aws_route53_zone.cis64[each.key].arn
      },
      {
        Sid      = "CertificateDnsFind"
        Effect   = "Allow"
        Action   = ["route53:ListHostedZones", "route53:ListHostedZonesByName", "route53:GetChange"]
        Resource = "*" # These actions do not support specific resources.
      },
      {
        Sid      = "SetupMail"
        Effect   = "Allow"
        Action   = "ses:SendEmail"
        Resource = "arn:${data.aws_partition.current.partition}:ses:${var.aws_region}:${data.aws_caller_identity.current.account_id}:identity/${var.cis64_mail_domain}"
        Condition = {
          StringEquals = { "ses:FromAddress" = var.cis64_mail_from }
        }
      },
    ]
  })
}

# Certificate for the visitor-facing name (CloudFront needs it in us-east-1).
resource "aws_acm_certificate" "cis64" {
  for_each = local.cis64

  domain_name       = var.cis64_domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# One name, so one validation record.
resource "aws_route53_record" "cis64_validation" {
  for_each = local.cis64

  zone_id         = data.aws_route53_zone.cis64[each.key].zone_id
  name            = one(aws_acm_certificate.cis64[each.key].domain_validation_options).resource_record_name
  type            = one(aws_acm_certificate.cis64[each.key].domain_validation_options).resource_record_type
  records         = [one(aws_acm_certificate.cis64[each.key].domain_validation_options).resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "cis64" {
  for_each = local.cis64

  certificate_arn         = aws_acm_certificate.cis64[each.key].arn
  validation_record_fqdns = [aws_route53_record.cis64_validation[each.key].fqdn]
}

# "/" and "/cis64" go to /cis64/; anything outside /cis64/ (the lab's own pages) is not served
# on this name.
resource "aws_cloudfront_function" "cis64" {
  for_each = local.cis64

  name    = "${var.name_prefix}-cis64-paths"
  runtime = "cloudfront-js-2.0"
  publish = true
  comment = "Serve only /cis64/ on the CIS 64 name"
  code    = <<-JS
    function handler(event) {
      var uri = event.request.uri;
      if (uri === '/' || uri === '/cis64') {
        return { statusCode: 302, statusDescription: 'Found', headers: { location: { value: '/cis64/' } } };
      }
      if (uri.indexOf('/cis64/') !== 0) {
        return { statusCode: 404, statusDescription: 'Not Found' };
      }
      return event.request;
    }
  JS
}

resource "aws_cloudfront_distribution" "cis64" {
  for_each = local.cis64

  comment         = "${var.name_prefix} CIS 64 Final subsite"
  enabled         = true
  http_version    = "http2and3"
  is_ipv6_enabled = true
  price_class     = "PriceClass_100"
  aliases         = [var.cis64_domain_name]

  origin {
    origin_id   = "iis-https"
    domain_name = var.cis64_origin_name

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # Nothing is cached: pages are per signed-in person. Cookies, query strings and posts pass
  # through; Host is the origin name, which matches the certificate on IIS.
  default_cache_behavior {
    target_origin_id           = "iis-https"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.none[each.key].id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.cis64[each.key].id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security[each.key].id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.cis64[each.key].arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.cis64[each.key].certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  depends_on = [aws_route53_record.cis64_origin]
}

resource "aws_route53_record" "cis64_site" {
  for_each = { for pair in setproduct(keys(local.cis64), ["A", "AAAA"]) : "${pair[0]}-${pair[1]}" => pair }

  zone_id = data.aws_route53_zone.cis64[each.value[0]].zone_id
  name    = var.cis64_domain_name
  type    = each.value[1]

  alias {
    name                   = aws_cloudfront_distribution.cis64[each.value[0]].domain_name
    zone_id                = aws_cloudfront_distribution.cis64[each.value[0]].hosted_zone_id
    evaluate_target_health = false
  }
}

output "cis64_url" {
  description = "CIS 64 Final subsite, or null when it is turned off."
  value       = length(local.cis64) == 0 ? null : "https://${var.cis64_domain_name}/cis64/"
}

output "cis64_web_instance_id" {
  description = "WEB01's id, for running cis64/server/deploy-web01.ps1 with Run Command."
  value       = one([for i in aws_instance.web : i.id])
}
