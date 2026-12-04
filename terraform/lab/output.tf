output "cloudfront_url" {
  description = "CloudFront site root (static)."
  value       = "https://${aws_cloudfront_distribution.site.domain_name}/"
}

output "cloudfront_domain" {
  value = aws_cloudfront_distribution.site.domain_name
}

output "alb_url" {
  description = "DB-backed application over HTTPS (self-signed certificate)."
  value       = "https://${aws_lb.app.dns_name}/"
}

output "alb_api_status_url" {
  description = "JSON proving the database is queried per request."
  value       = "https://${aws_lb.app.dns_name}/api/status"
}

output "static_bucket" {
  value = aws_s3_bucket.site.bucket
}

output "db_endpoint" {
  value     = aws_db_instance.app.endpoint
  sensitive = true
}

output "cloudfront_api_url" {
  description = "Database-backed API through CloudFront (no domain required)."
  value       = "https://${aws_cloudfront_distribution.site.domain_name}/api/status"
}
