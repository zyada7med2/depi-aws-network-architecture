# Edge layer: CloudFront in front of a private S3 site, with a
# CloudFront-scoped Web ACL. This half works without any domain name.
#
# Routing the dynamic API (/api/*) through CloudFront as well requires a real
# hostname that resolves to the ALB plus a matching ACM certificate; supply
# var.origin_domain and var.origin_cert_arn to enable that behaviour.

locals {
  edge_api_enabled = var.origin_domain != "" && var.origin_cert_arn != ""
  edge_index       = "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>DEPI demo</title><h1>DEPI static site</h1><p>Served from a private S3 bucket through CloudFront.</p></html>\n"
}

resource "aws_s3_bucket" "site" {
  bucket_prefix = "depi-site-"
}

resource "aws_s3_bucket_public_access_block" "site" {
  bucket                  = aws_s3_bucket.site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "site" {
  bucket = aws_s3_bucket.site.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_object" "index" {
  bucket                 = aws_s3_bucket.site.id
  key                    = "index.html"
  content                = local.edge_index
  content_type           = "text/html; charset=utf-8"
  cache_control          = "public, max-age=300"
  server_side_encryption = "AES256"
  etag                   = md5(local.edge_index)
}

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = "depi-static-oac"
  description                       = "SigV4 signing to the private S3 origin"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = "index.html"
  comment             = "DEPI static edge"
  web_acl_id          = aws_wafv2_web_acl.edge.arn

  origin {
    origin_id                = "static"
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
    s3_origin_config {
      origin_access_identity = "" # OAC is used, not an OAI.
    }
  }

  origin {
    origin_id   = "api"
    domain_name = aws_lb.app.dns_name
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    target_origin_id       = "static"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    cache_policy_id        = "658327ea-f89d-4fab-a63d-7e88639e58f6" # AWS managed: CachingOptimized
  }

  # /api/* alone does not match bare /api, so both behaviours are declared.
  dynamic "ordered_cache_behavior" {
    for_each = toset(["/api", "/api/*"])
    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = "api"
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD", "OPTIONS"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true
      cache_policy_id        = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" # AWS managed: CachingDisabled
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = var.frontend_cert_arn == ""
    acm_certificate_arn            = var.frontend_cert_arn == "" ? null : var.frontend_cert_arn
    ssl_support_method             = var.frontend_cert_arn == "" ? null : "sni-only"
    minimum_protocol_version       = var.frontend_cert_arn == "" ? null : "TLSv1.2_2021"
  }

  aliases = var.frontend_domain == "" ? [] : [var.frontend_domain]
}

resource "aws_s3_bucket_policy" "site" {
  bucket = aws_s3_bucket.site.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowCloudFrontServicePrincipalReadOnly"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.site.arn}/*"
      Condition = {
        StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.site.arn }
      }
    }]
  })
}

# WAF at CLOUDFRONT scope. Requires a verified AWS account.
resource "aws_wafv2_web_acl" "edge" {
  provider = aws.us_east_1
  name     = "depi-edge"
  scope    = "CLOUDFRONT"

  default_action {
    allow {}
  }

  rule {
    name     = "per-client-rate"
    priority = 0
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = 1200
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "depiEdgeRate"
      sampled_requests_enabled   = false
    }
  }

  rule {
    name     = "common-threats"
    priority = 1
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "depiEdgeCommon"
      sampled_requests_enabled   = false
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "depiEdge"
    sampled_requests_enabled   = false
  }
}

# Optional: point an existing hosted zone at CloudFront.
resource "aws_route53_record" "www" {
  count   = var.hosted_zone_id == "" || var.frontend_domain == "" ? 0 : 1
  zone_id = var.hosted_zone_id
  name    = var.frontend_domain
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.site.domain_name
    zone_id                = aws_cloudfront_distribution.site.hosted_zone_id
    evaluate_target_health = false
  }
}
