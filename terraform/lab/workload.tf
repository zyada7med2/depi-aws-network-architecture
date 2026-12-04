locals {
  workload_az_keys = ["a", "b"]
  workload_spokes  = toset(["spoke_a", "spoke_b"])
  origin_gate_name = "X-Origin-Verify"
}

# Standalone rules allow SG-to-SG references without a group creation cycle.
data "aws_kms_key" "secrets" {
  key_id = "alias/aws/secretsmanager"
}

resource "aws_security_group" "alb" {
  name_prefix = "depi-alb-"
  description = "CloudFront HTTPS origin"
  vpc_id      = aws_vpc.main.id
}

resource "aws_security_group" "app" {
  name_prefix = "depi-app-"
  description = "App targets and private SSM clients"
  vpc_id      = aws_vpc.main.id
}

resource "aws_security_group" "rds" {
  name_prefix = "depi-db-"
  description = "PostgreSQL from app instances only"
  vpc_id      = aws_vpc.main.id
}

data "aws_ec2_managed_prefix_list" "cloudfront_origin" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_vpc_security_group_ingress_rule" "alb_lab_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_ingress_rule" "alb_cloudfront" {
  security_group_id = aws_security_group.alb.id
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront_origin.id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

resource "aws_vpc_security_group_egress_rule" "app_to_db" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.rds.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "app_private_https" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.endpoints.id
  description                  = "Reach private SSM management endpoints only"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

# Gateway endpoints have no SG; use the S3 managed prefix list for egress.
resource "aws_vpc_security_group_egress_rule" "app_s3_https" {
  security_group_id = aws_security_group.app.id
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_iam_role" "workload_session" {
  name_prefix = "depi-app-session-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Session Manager only, not S3, Secrets Manager, Patch Manager or admin.
# These registration/channel operations do not support resource-level ARNs.
resource "aws_iam_role_policy" "workload_session" {
  name = "agent-and-session-channels"
  role = aws_iam_role.workload_session.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ssm:UpdateInstanceInformation",
        "ssmmessages:CreateControlChannel",
        "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel",
        "ssmmessages:OpenDataChannel",
      ]
      Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
        Resource = aws_db_instance.app.master_user_secret[0].secret_arn
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = data.aws_kms_key.secrets.arn
    }]
  })
}

resource "aws_iam_instance_profile" "workload_session" {
  name_prefix = "depi-app-session-"
  role        = aws_iam_role.workload_session.name
}

resource "aws_launch_template" "app" {
  name_prefix   = "depi-app-"
  image_id      = local.app_ami
  instance_type = "t3.micro"

  iam_instance_profile {
    name = aws_iam_instance_profile.workload_session.name
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    delete_on_termination       = true
    security_groups             = [aws_security_group.app.id]
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      encrypted             = true
      delete_on_termination = true
      volume_type           = "gp3"
    }
  }

  # All runtime dependencies are in the AMI. The service does not need IMDS.
  user_data = base64encode(templatefile("${path.module}/guest/app-bootstrap.sh.tftpl", {
    region     = var.region
    secret_arn = aws_db_instance.app.master_user_secret[0].secret_arn
    db_host    = aws_db_instance.app.address
    db_port    = aws_db_instance.app.port
    db_name    = "appdb"
    server_py  = file("${path.module}/guest/api-server.py")
  }))
}

resource "aws_lb" "app" {
  name_prefix                = "dpapp-"
  internal                   = false
  load_balancer_type         = "application"
  subnets                    = [for k in local.workload_az_keys : aws_subnet.public[k].id]
  security_groups            = [aws_security_group.alb.id]
  drop_invalid_header_fields = true
}

resource "aws_lb_target_group" "app" {
  name_prefix = "dpapi-"
  vpc_id      = aws_vpc.main.id
  target_type = "instance"
  protocol    = "HTTP"
  port        = 8080

  health_check {
    enabled  = true
    protocol = "HTTP"
    port     = "traffic-port"
    path     = "/health"
    matcher  = "200"
  }
}

resource "aws_lb_listener" "app_https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.app_acm.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

resource "aws_autoscaling_group" "app" {
  name_prefix               = "depi-app-"
  min_size                  = 2
  desired_capacity          = 2
  max_size                  = 4
  vpc_zone_identifier       = [for k in local.workload_az_keys : aws_subnet.app[k].id]
  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 180

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 150
    }
  }

  tag {
    key                 = "Name"
    value               = "depi-api"
    propagate_at_launch = true
  }

  depends_on = [aws_iam_role_policy.workload_session]

  lifecycle {
    ignore_changes = [desired_capacity] # Target tracking owns this after initialization.
  }
}

resource "aws_autoscaling_policy" "app_cpu" {
  name                   = "depi-api-cpu"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 60
  }
}

resource "aws_db_subnet_group" "app" {
  name_prefix = "depi-data-"
  subnet_ids  = [for k in local.workload_az_keys : aws_subnet.data[k].id]
}

resource "aws_db_instance" "app" {
  identifier_prefix           = "depi-app-"
  engine                      = "postgres"
  instance_class              = "db.t4g.micro"
  allocated_storage           = 20
  storage_type                = "gp3"
  storage_encrypted           = true
  db_name                     = "appdb"
  username                    = "appadmin"
  manage_master_user_password = true
  port                        = 5432
  db_subnet_group_name        = aws_db_subnet_group.app.name
  vpc_security_group_ids      = [aws_security_group.rds.id]
  publicly_accessible         = false
  multi_az                    = true
  backup_retention_period     = 7
  deletion_protection         = false
  skip_final_snapshot         = true
  final_snapshot_identifier   = "${aws_db_subnet_group.app.name}-final"
}

# Passive routing probes: stateful ICMP echo from the hub only. No IAM profile,
# key pair, default SG, public address, initiating egress, or inbound TCP.
resource "aws_security_group" "spoke_probe" {
  for_each    = local.workload_spokes
  name_prefix = "depi-probe-"
  description = "Private hub-to-spoke route probe"
  vpc_id      = aws_subnet.satellite[each.key].vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "spoke_echo" {
  for_each          = local.workload_spokes
  security_group_id = aws_security_group.spoke_probe[each.key].id
  cidr_ipv4         = aws_vpc.main.cidr_block
  ip_protocol       = "icmp"
  from_port         = 8
  to_port           = 0
}

resource "aws_vpc_security_group_egress_rule" "app_probe_echo" {
  for_each          = local.workload_spokes
  security_group_id = aws_security_group.app.id
  cidr_ipv4         = aws_subnet.satellite[each.key].cidr_block
  ip_protocol       = "icmp"
  from_port         = 8
  to_port           = 0
}

resource "aws_instance" "spoke_probe" {
  for_each                    = local.workload_spokes
  ami                         = local.app_ami
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.satellite[each.key].id
  vpc_security_group_ids      = [aws_security_group.spoke_probe[each.key].id]
  associate_public_ip_address = false

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = { Name = "depi-probe-${each.key}" }
}

resource "tls_private_key" "app_acm" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "app_acm" {
  private_key_pem       = tls_private_key.app_acm.private_key_pem
  validity_period_hours = 72
  allowed_uses          = ["server_auth"]
  subject {
    common_name  = aws_lb.app.dns_name
    organization = "DEPI lab"
  }
  dns_names = [aws_lb.app.dns_name]
}

resource "aws_acm_certificate" "app_acm" {
  private_key      = tls_private_key.app_acm.private_key_pem
  certificate_body = tls_self_signed_cert.app_acm.cert_pem
}

# Regional WAF attached directly to the ALB. CloudFront is unavailable on this
# account, but WAFv2 REGIONAL scope does not depend on it.
resource "aws_wafv2_web_acl" "alb" {
  name  = "depi-alb-waf"
  scope = "REGIONAL"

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
      metric_name                = "depiAlbRate"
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
      metric_name                = "depiAlbCommon"
      sampled_requests_enabled   = false
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "depiAlbWaf"
    sampled_requests_enabled   = false
  }
}

resource "aws_wafv2_web_acl_association" "alb" {
  resource_arn = aws_lb.app.arn
  web_acl_arn  = aws_wafv2_web_acl.alb.arn
}

# Private access to the RDS-managed credential. No internet egress required.
resource "aws_vpc_endpoint" "secretsmanager" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.secretsmanager"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [for s in aws_subnet.app : s.id]
  security_group_ids  = [aws_security_group.endpoints.id]
}
