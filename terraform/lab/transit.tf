locals {
  net_spokes = { for k, v in local.net_satellites : k => v if k != "extra" }
  net_app_spoke_pairs = {
    for p in setproduct(keys(local.net_az), keys(local.net_spokes)) :
    "${p[0]}/${p[1]}" => { az = p[0], spoke = p[1] }
  }
}

resource "aws_vpc" "satellite" {
  for_each   = local.net_satellites
  cidr_block = each.value
  tags       = { Name = "depi-${each.key}" }
}

resource "aws_subnet" "satellite" {
  for_each                = aws_vpc.satellite
  vpc_id                  = each.value.id
  availability_zone       = "${var.region}a"
  cidr_block              = cidrsubnet(each.value.cidr_block, 8, 1)
  map_public_ip_on_launch = false
  tags                    = { Name = "${each.key}-test" }
}

resource "aws_route_table" "satellite" {
  for_each = aws_vpc.satellite
  vpc_id   = each.value.id
  tags     = { Name = "${each.key}-test" }
}

resource "aws_route_table_association" "satellite" {
  for_each       = aws_subnet.satellite
  subnet_id      = each.value.id
  route_table_id = aws_route_table.satellite[each.key].id
}

resource "aws_ec2_transit_gateway" "hub" {
  description                     = "DEPI Main and isolated spokes"
  default_route_table_association = "disable"
  default_route_table_propagation = "disable"
  tags                            = { Name = "depi-hub" }
}

resource "aws_ec2_transit_gateway_vpc_attachment" "main" {
  transit_gateway_id                              = aws_ec2_transit_gateway.hub.id
  vpc_id                                          = aws_vpc.main.id
  subnet_ids                                      = [for s in aws_subnet.app : s.id]
  transit_gateway_default_route_table_association = false
  transit_gateway_default_route_table_propagation = false
}

resource "aws_ec2_transit_gateway_vpc_attachment" "spoke" {
  for_each                                        = local.net_spokes
  transit_gateway_id                              = aws_ec2_transit_gateway.hub.id
  vpc_id                                          = aws_vpc.satellite[each.key].id
  subnet_ids                                      = [aws_subnet.satellite[each.key].id]
  transit_gateway_default_route_table_association = false
  transit_gateway_default_route_table_propagation = false
}

# TGW looks up a packet in the table associated with the *ingress* attachment.
resource "aws_ec2_transit_gateway_route_table" "main" {
  transit_gateway_id = aws_ec2_transit_gateway.hub.id
  tags               = { Name = "from-main" }
}

resource "aws_ec2_transit_gateway_route_table" "spokes" {
  transit_gateway_id = aws_ec2_transit_gateway.hub.id
  tags               = { Name = "from-spokes" }
}

resource "aws_ec2_transit_gateway_route_table_association" "main" {
  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.main.id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.main.id
}

resource "aws_ec2_transit_gateway_route_table_association" "spoke" {
  for_each                       = aws_ec2_transit_gateway_vpc_attachment.spoke
  transit_gateway_attachment_id  = each.value.id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.spokes.id
}

resource "aws_ec2_transit_gateway_route" "from_main" {
  for_each                       = local.net_spokes
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.main.id
  destination_cidr_block         = each.value
  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.spoke[each.key].id
}

resource "aws_ec2_transit_gateway_route" "from_spokes" {
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.spokes.id
  destination_cidr_block         = aws_vpc.main.cidr_block
  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.main.id
}

resource "aws_route" "app_to_spoke" {
  for_each               = local.net_app_spoke_pairs
  route_table_id         = aws_route_table.app[each.value.az].id
  destination_cidr_block = local.net_spokes[each.value.spoke]
  transit_gateway_id     = aws_ec2_transit_gateway.hub.id
  depends_on             = [aws_ec2_transit_gateway_vpc_attachment.main]
}

resource "aws_route" "spoke_to_main" {
  for_each               = local.net_spokes
  route_table_id         = aws_route_table.satellite[each.key].id
  destination_cidr_block = aws_vpc.main.cidr_block
  transit_gateway_id     = aws_ec2_transit_gateway.hub.id
  depends_on             = [aws_ec2_transit_gateway_vpc_attachment.spoke]
}

resource "aws_vpc_peering_connection" "extra" {
  vpc_id      = aws_vpc.main.id
  peer_vpc_id = aws_vpc.satellite["extra"].id
  auto_accept = true
  tags        = { Name = "main-extra" }
}

resource "aws_route" "app_to_extra" {
  for_each                  = aws_route_table.app
  route_table_id            = each.value.id
  destination_cidr_block    = aws_vpc.satellite["extra"].cidr_block
  vpc_peering_connection_id = aws_vpc_peering_connection.extra.id
}

resource "aws_route" "extra_to_main" {
  route_table_id            = aws_route_table.satellite["extra"].id
  destination_cidr_block    = aws_vpc.main.cidr_block
  vpc_peering_connection_id = aws_vpc_peering_connection.extra.id
}
