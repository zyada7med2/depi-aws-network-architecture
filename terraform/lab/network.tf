locals {
  net_az        = { a = 1, b = 2 }
  net_main_cidr = "10.0.0.0/16"
  net_satellites = {
    spoke_a = "10.1.0.0/16"
    spoke_b = "10.2.0.0/16"
    extra   = "10.3.0.0/16"
  }
}

resource "aws_vpc" "main" {
  cidr_block           = local.net_main_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "depi-main" }
}

resource "aws_subnet" "public" {
  for_each                = local.net_az
  vpc_id                  = aws_vpc.main.id
  availability_zone       = "${var.region}${each.key}"
  cidr_block              = cidrsubnet(local.net_main_cidr, 8, each.value)
  map_public_ip_on_launch = false
  tags                    = { Name = "public-${each.key}" }
}

resource "aws_subnet" "app" {
  for_each                = local.net_az
  vpc_id                  = aws_vpc.main.id
  availability_zone       = "${var.region}${each.key}"
  cidr_block              = cidrsubnet(local.net_main_cidr, 8, 10 + each.value)
  map_public_ip_on_launch = false
  tags                    = { Name = "app-${each.key}" }
}

resource "aws_subnet" "data" {
  for_each                = local.net_az
  vpc_id                  = aws_vpc.main.id
  availability_zone       = "${var.region}${each.key}"
  cidr_block              = cidrsubnet(local.net_main_cidr, 8, 20 + each.value)
  map_public_ip_on_launch = false
  tags                    = { Name = "data-${each.key}" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "public" }
}

resource "aws_route" "public_default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_eip" "nat" {
  for_each = local.net_az
  domain   = "vpc"
}

resource "aws_nat_gateway" "az" {
  for_each          = local.net_az
  allocation_id     = aws_eip.nat[each.key].id
  subnet_id         = aws_subnet.public[each.key].id
  connectivity_type = "public"
  depends_on        = [aws_internet_gateway.main]
}

resource "aws_route_table" "app" {
  for_each = local.net_az
  vpc_id   = aws_vpc.main.id
  tags     = { Name = "app-${each.key}" }
}

resource "aws_route" "app_default" {
  for_each               = local.net_az
  route_table_id         = aws_route_table.app[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.az[each.key].id
}

resource "aws_route_table_association" "app" {
  for_each       = aws_subnet.app
  subnet_id      = each.value.id
  route_table_id = aws_route_table.app[each.key].id
}

resource "aws_route_table" "data" {
  vpc_id = aws_vpc.main.id
  route  = [] # No custom routes; AWS retains the VPC-local route.
  tags   = { Name = "isolated-data" }
}

resource "aws_route_table_association" "data" {
  for_each       = aws_subnet.data
  subnet_id      = each.value.id
  route_table_id = aws_route_table.data.id
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
}

resource "aws_vpc_endpoint_route_table_association" "s3" {
  for_each        = aws_route_table.app
  vpc_endpoint_id = aws_vpc_endpoint.s3.id
  route_table_id  = each.value.id
}

resource "aws_security_group" "endpoints" {
  name_prefix = "depi-endpoints-"
  description = "SSM endpoint ENIs; replies to accepted connections are stateful"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "endpoint_https" {
  security_group_id            = aws_security_group.endpoints.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_endpoint" "ssm" {
  for_each            = toset(["ssm", "ssmmessages"])
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [for s in aws_subnet.app : s.id]
  security_group_ids  = [aws_security_group.endpoints.id]
}

locals {
  net_public_blocks = [for s in aws_subnet.public : s.cidr_block]
  net_app_blocks    = [for s in aws_subnet.app : s.cidr_block]
  net_data_blocks   = [for s in aws_subnet.data : s.cidr_block]
  net_test_blocks   = [for s in aws_subnet.satellite : s.cidr_block]
  net_any           = ["0.0.0.0/0"]

  # Each row is [IP protocol number, low port, high port, IPv4 CIDRs].
  # For ICMP (-1, -1) denotes all types/codes for the probe subnets only.
  net_web = [["6", 80, 80, local.net_any], ["6", 443, 443, local.net_any]]
  # ALB/NAT require client ephemeral ports in the public tier in both directions.
  net_edge  = concat(local.net_web, [["6", 1024, 65535, local.net_any]])
  net_probe = [["1", -1, -1, local.net_app_blocks]]
  net_acl = merge({
    public = { ingress = local.net_edge, egress = local.net_edge }
    app = {
      ingress = [
        ["6", 8080, 8080, local.net_public_blocks], # ALB targets / health checks
        ["6", 443, 443, local.net_app_blocks],      # cross-AZ endpoint ENIs
        ["6", 32768, 65535, local.net_any],         # Linux client replies, excluding target port 8080
        ["1", -1, -1, local.net_test_blocks],
      ]
      egress = concat(local.net_web, [
        ["6", 5432, 5432, local.net_data_blocks],
        ["6", 1024, 65535, concat(local.net_app_blocks, local.net_public_blocks)],
        ["1", -1, -1, local.net_test_blocks],
      ])
    }
    data = {
      ingress = [["6", 5432, 5432, local.net_app_blocks]]
      egress  = [["6", 1024, 65535, local.net_app_blocks]]
    }
  }, { for k in keys(local.net_satellites) : k => { ingress = local.net_probe, egress = local.net_probe } })

  net_acl_targets = merge({
    public = { vpc = aws_vpc.main.id, subnets = [for s in aws_subnet.public : s.id] }
    app    = { vpc = aws_vpc.main.id, subnets = [for s in aws_subnet.app : s.id] }
    data   = { vpc = aws_vpc.main.id, subnets = [for s in aws_subnet.data : s.id] }
  }, { for k, s in aws_subnet.satellite : k => { vpc = aws_vpc.satellite[k].id, subnets = [s.id] } })

  net_rules = flatten([
    for tier, policy in local.net_acl : [
      for direction, rows in policy : [
        for i, row in rows : [
          for j, cidr in row[3] : {
            key      = "${tier}/${direction}/${i}/${j}"
            tier     = tier
            egress   = direction == "egress"
            number   = 100 + 10 * i + j
            protocol = row[0]
            low      = row[1]
            high     = row[2]
            cidr     = cidr
          }
        ]
      ]
    ]
  ])
}

resource "aws_network_acl" "tier" {
  for_each   = local.net_acl_targets
  vpc_id     = each.value.vpc
  subnet_ids = each.value.subnets
  tags       = { Name = "depi-${each.key}" }
}

# Custom NACLs deny traffic not matched by a numbered allow rule.
resource "aws_network_acl_rule" "allow" {
  for_each       = { for r in local.net_rules : r.key => r }
  network_acl_id = aws_network_acl.tier[each.value.tier].id
  egress         = each.value.egress
  rule_number    = each.value.number
  rule_action    = "allow"
  protocol       = each.value.protocol
  cidr_block     = each.value.cidr
  from_port      = each.value.protocol == "6" ? each.value.low : null
  to_port        = each.value.protocol == "6" ? each.value.high : null
  icmp_type      = each.value.protocol == "1" ? each.value.low : null
  icmp_code      = each.value.protocol == "1" ? each.value.high : null
}
