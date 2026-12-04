
# Plain-HTTP listener so CloudFront can reach the ALB without owning a domain.
# CloudFront-to-origin traffic stays inside the AWS network.
resource "aws_lb_listener" "app_http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# Only CloudFront's origin-facing addresses may use that listener.
resource "aws_vpc_security_group_ingress_rule" "alb_cloudfront_http" {
  security_group_id = aws_security_group.alb.id
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront_origin.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}
