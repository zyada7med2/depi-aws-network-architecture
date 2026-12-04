variable "region" {
  type    = string
  default = "us-east-1"
  validation {
    condition     = var.region == "us-east-1"
    error_message = "The AZ, ACM and CloudFront/WAF fixtures use us-east-1."
  }
}

variable "ami_id" {
  type        = string
  description = "Optional AMI override. Leave null to use the newest Amazon Linux 2023 image automatically."
  default     = null
}

variable "origin_cert_arn" {
  type        = string
  default     = ""
  description = "Optional ACM certificate on the ALB matching origin_domain. Empty disables the CloudFront API origin."
}

variable "hosted_zone_id" {
  type        = string
  default     = ""
  description = "Optional Route 53 zone. Empty means no DNS record is created."
}

variable "client_server_cert_arn" {
  type        = string
  default     = ""
  description = "Optional. Leave empty to generate a self-signed server certificate automatically."
}

variable "client_ca_cert_arn" {
  type        = string
  default     = ""
  description = "Optional. Leave empty to generate a self-signed client CA automatically."
}

variable "enable_vpn_lab" {
  type        = bool
  description = "Include both VPN labs in the local mock plan, not a live deployment switch."
  default     = false
}


variable "frontend_domain" {
  type        = string
  default     = ""
  description = "Optional public hostname for the CloudFront site. Empty uses the default cloudfront.net name."
}

variable "frontend_cert_arn" {
  type        = string
  default     = ""
  description = "Optional ACM certificate in us-east-1 covering frontend_domain."
}

variable "origin_domain" {
  type        = string
  default     = ""
  description = "Optional hostname resolving to the ALB. Set together with origin_cert_arn to route /api/* through CloudFront."
}
