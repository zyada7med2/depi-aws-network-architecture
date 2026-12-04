locals {
  vpn_n         = var.enable_vpn_lab ? 1 : 0
  vpn_site_cidr = "192.168.0.0/24"
  vpn_app_keys  = var.enable_vpn_lab ? toset(["a", "b"]) : toset([])
  vpn_segments = var.enable_vpn_lab ? {
    wan      = "192.168.0.0/28"
    inside   = "192.168.0.16/28"
    workload = "192.168.0.128/25"
  } : {}
  vpn_nics       = var.enable_vpn_lab ? toset(["wan", "inside"]) : toset([])
  vpn_service_ip = cidrhost(aws_subnet.app["a"].cidr_block, 10)
  vpn_service    = "${local.vpn_service_ip}/32"
}

resource "aws_vpc" "vpn_site" {
  count      = local.vpn_n
  cidr_block = local.vpn_site_cidr
  tags       = { Name = "vpn-simulated-site" }
}

resource "aws_subnet" "vpn_site" {
  for_each                = local.vpn_segments
  vpc_id                  = aws_vpc.vpn_site[0].id
  availability_zone       = aws_subnet.app["a"].availability_zone
  cidr_block              = each.value
  map_public_ip_on_launch = false
  tags                    = { Name = "vpn-site-${each.key}" }
}

resource "aws_internet_gateway" "vpn_wan" {
  count  = local.vpn_n
  vpc_id = aws_vpc.vpn_site[0].id
}

resource "aws_route_table" "vpn_site" {
  for_each = local.vpn_segments
  vpc_id   = aws_vpc.vpn_site[0].id
  tags     = { Name = "vpn-site-${each.key}" }
}

resource "aws_route_table_association" "vpn_site" {
  for_each       = local.vpn_segments
  subnet_id      = aws_subnet.vpn_site[each.key].id
  route_table_id = aws_route_table.vpn_site[each.key].id
}

# The ENIs depend on the SG objects, never on rules that need tunnel addresses.
resource "aws_security_group" "vpn_nic" {
  for_each    = local.vpn_nics
  name_prefix = "vpn-site-${each.key}-"
  description = "Simulated site gateway ${each.key} interface"
  vpc_id      = aws_vpc.vpn_site[0].id
}

resource "aws_network_interface" "vpn_gateway" {
  for_each          = local.vpn_nics
  subnet_id         = aws_subnet.vpn_site[each.key].id
  security_groups   = [aws_security_group.vpn_nic[each.key].id]
  source_dest_check = false
  tags              = { Name = "vpn-gateway-${each.key}" }
}

resource "aws_instance" "vpn_gateway" {
  count = local.vpn_n
  ami   = local.app_ami
  user_data = templatefile("${path.module}/guest/site-gateway.sh.tftpl", {
    peer1      = aws_vpn_connection.vpn_site[0].tunnel1_address
    peer2      = aws_vpn_connection.vpn_site[0].tunnel2_address
    outside_id = aws_eip.vpn_gateway[0].public_ip
    inside_ip  = aws_network_interface.vpn_gateway["inside"].private_ip
    inside_gw  = cidrhost(aws_subnet.vpn_site["inside"].cidr_block, 1)
    site_cidr  = local.vpn_site_cidr
    branch_net = aws_subnet.vpn_site["workload"].cidr_block
    main_net   = aws_vpc.main.cidr_block
  })
  instance_type = "t3.micro"

  network_interface {
    device_index         = 0
    network_interface_id = aws_network_interface.vpn_gateway["wan"].id
  }

  network_interface {
    device_index         = 1
    network_interface_id = aws_network_interface.vpn_gateway["inside"].id
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    encrypted = true
  }

  tags = { Name = "vpn-simulated-customer-gateway" }
}

resource "aws_eip" "vpn_gateway" {
  count  = local.vpn_n
  domain = "vpc"
}

resource "aws_eip_association" "vpn_gateway" {
  count                = local.vpn_n
  allocation_id        = aws_eip.vpn_gateway[0].id
  network_interface_id = aws_network_interface.vpn_gateway["wan"].id
  depends_on           = [aws_instance.vpn_gateway, aws_internet_gateway.vpn_wan]
}

resource "aws_customer_gateway" "vpn_site" {
  count      = local.vpn_n
  type       = "ipsec.1"
  bgp_asn    = 65010 # Required CGW field; the VPN uses static routing.
  ip_address = aws_eip.vpn_gateway[0].public_ip
}

resource "aws_vpn_connection" "vpn_site" {
  count                    = local.vpn_n
  type                     = "ipsec.1"
  customer_gateway_id      = aws_customer_gateway.vpn_site[0].id
  transit_gateway_id       = aws_ec2_transit_gateway.hub.id
  static_routes_only       = true
  local_ipv4_network_cidr  = local.vpn_site_cidr
  remote_ipv4_network_cidr = aws_vpc.main.cidr_block
  tunnel1_ike_versions     = ["ikev2"]
  tunnel2_ike_versions     = ["ikev2"]
  tunnel1_preshared_key    = local.vpn_psk_tunnel1
  tunnel2_preshared_key    = local.vpn_psk_tunnel2

  lifecycle {
    precondition {
      condition = (
        aws_ec2_transit_gateway.hub.default_route_table_association == "disable" &&
        aws_ec2_transit_gateway.hub.default_route_table_propagation == "disable"
      )
      error_message = "Disable hub default association and propagation to isolate the VPN attachment."
    }
  }
}

locals {
  # Only the map VALUES depend on AWS choosing the public outside addresses.
  vpn_peer_mask = 32
  vpn_peers = var.enable_vpn_lab ? {
    t1 = "${aws_vpn_connection.vpn_site[0].tunnel1_address}/${local.vpn_peer_mask}"
    t2 = "${aws_vpn_connection.vpn_site[0].tunnel2_address}/${local.vpn_peer_mask}"
  } : {}
  vpn_udp = {
    for p in setproduct(keys(local.vpn_peers), [500, 4500]) : "${p[0]}-${p[1]}" => {
      cidr = local.vpn_peers[p[0]]
      port = p[1]
    }
  }
}

resource "aws_route" "vpn_outer_peer" {
  for_each               = local.vpn_peers
  route_table_id         = aws_route_table.vpn_site["wan"].id
  destination_cidr_block = each.value
  gateway_id             = aws_internet_gateway.vpn_wan[0].id
}

resource "aws_vpc_security_group_ingress_rule" "vpn_outer" {
  for_each          = local.vpn_udp
  security_group_id = aws_security_group.vpn_nic["wan"].id
  ip_protocol       = "udp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

resource "aws_vpc_security_group_egress_rule" "vpn_outer" {
  for_each          = local.vpn_udp
  security_group_id = aws_security_group.vpn_nic["wan"].id
  ip_protocol       = "udp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

# Cleartext uses a different ENI. Workloads have no route to the internet.
resource "aws_route" "vpn_workload_main" {
  count                  = local.vpn_n
  route_table_id         = aws_route_table.vpn_site["workload"].id
  destination_cidr_block = aws_vpc.main.cidr_block
  network_interface_id   = aws_network_interface.vpn_gateway["inside"].id
}

resource "aws_vpc_security_group_ingress_rule" "vpn_inside" {
  count             = local.vpn_n
  security_group_id = aws_security_group.vpn_nic["inside"].id
  cidr_ipv4         = aws_subnet.vpn_site["workload"].cidr_block
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "vpn_inside" {
  count             = local.vpn_n
  security_group_id = aws_security_group.vpn_nic["inside"].id
  cidr_ipv4         = aws_subnet.vpn_site["workload"].cidr_block
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_ec2_transit_gateway_route_table" "vpn_only" {
  count              = local.vpn_n
  transit_gateway_id = aws_ec2_transit_gateway.hub.id
  tags               = { Name = "vpn-to-main-only" }
}

resource "aws_ec2_transit_gateway_route_table_association" "vpn_only" {
  count                          = local.vpn_n
  transit_gateway_attachment_id  = aws_vpn_connection.vpn_site[0].transit_gateway_attachment_id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.vpn_only[0].id
}

locals {
  vpn_tables = {
    vpn    = one(aws_ec2_transit_gateway_route_table.vpn_only[*].id)
    main   = aws_ec2_transit_gateway_route_table.main.id
    spokes = aws_ec2_transit_gateway_route_table.spokes.id
  }
  vpn_next_hops = {
    main = aws_ec2_transit_gateway_vpc_attachment.main.id
    vpn  = one(aws_vpn_connection.vpn_site[*].transit_gateway_attachment_id)
  }
  # Each key names the ingress table; each table gets just one VPN-related route.
  vpn_paths = var.enable_vpn_lab ? {
    vpn    = { dst = aws_vpc.main.cidr_block, via = "main" }
    main   = { dst = local.vpn_site_cidr, via = "vpn" }
    spokes = { dst = local.vpn_site_cidr, via = null }
  } : {}
}

resource "aws_ec2_transit_gateway_route" "vpn_path" {
  for_each                       = local.vpn_paths
  transit_gateway_route_table_id = local.vpn_tables[each.key]
  destination_cidr_block         = each.value.dst
  blackhole                      = each.value.via == null
  transit_gateway_attachment_id  = each.value.via == null ? null : local.vpn_next_hops[each.value.via]
  depends_on                     = [aws_ec2_transit_gateway_route_table_association.vpn_only]
}

resource "aws_route" "vpn_main_app" {
  for_each               = local.vpn_app_keys
  route_table_id         = aws_route_table.app[each.key].id
  destination_cidr_block = local.vpn_site_cidr
  transit_gateway_id     = aws_ec2_transit_gateway.hub.id
  depends_on             = [aws_ec2_transit_gateway_vpc_attachment.main]
}

resource "aws_cloudwatch_log_group" "vpn_staff" {
  count             = local.vpn_n
  name              = "/vpn-lab/staff/connections"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_stream" "vpn_staff" {
  count          = local.vpn_n
  name           = "connections"
  log_group_name = aws_cloudwatch_log_group.vpn_staff[0].name
}

resource "aws_security_group" "vpn_staff" {
  count       = local.vpn_n
  name_prefix = "vpn-staff-"
  description = "Staff endpoint ENIs; HTTPS to the designated Main service only"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_egress_rule" "vpn_staff_https" {
  count             = local.vpn_n
  security_group_id = aws_security_group.vpn_staff[0].id
  cidr_ipv4         = local.vpn_service
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_ec2_client_vpn_endpoint" "vpn_staff" {
  count                  = local.vpn_n
  description            = "Staff access to the designated Main HTTPS service"
  server_certificate_arn = local.client_server_arn
  client_cidr_block      = "172.16.0.0/22"
  split_tunnel           = true
  transport_protocol     = "udp"
  vpn_port               = 443
  vpc_id                 = aws_vpc.main.id
  security_group_ids     = [aws_security_group.vpn_staff[0].id]

  authentication_options {
    type                       = "certificate-authentication"
    root_certificate_chain_arn = local.client_ca_arn
  }

  connection_log_options {
    enabled               = true
    cloudwatch_log_group  = aws_cloudwatch_log_group.vpn_staff[0].name
    cloudwatch_log_stream = aws_cloudwatch_log_stream.vpn_staff[0].name
  }

}

resource "aws_ec2_client_vpn_network_association" "vpn_staff" {
  for_each               = local.vpn_app_keys
  client_vpn_endpoint_id = aws_ec2_client_vpn_endpoint.vpn_staff[0].id
  subnet_id              = aws_subnet.app[each.key].id
}

resource "aws_ec2_client_vpn_authorization_rule" "vpn_staff_https" {
  count                  = local.vpn_n
  client_vpn_endpoint_id = aws_ec2_client_vpn_endpoint.vpn_staff[0].id
  target_network_cidr    = local.vpn_service
  authorize_all_groups   = true # Certificate-only authentication, bounded by this /32.
  depends_on             = [aws_ec2_client_vpn_network_association.vpn_staff]
}

# An actual target for the staff /32 and the simulated branch. Do not expose
# the application or database SGs to VPN clients to demonstrate connectivity.
resource "aws_security_group" "vpn_service" {
  count       = local.vpn_n
  name_prefix = "depi-vpn-https-"
  description = "Private lab HTTPS target; no outbound or public listener rules"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "vpn_service_staff" {
  count                        = local.vpn_n
  security_group_id            = aws_security_group.vpn_service[0].id
  referenced_security_group_id = aws_security_group.vpn_staff[0].id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_security_group_ingress_rule" "vpn_service_branch" {
  count             = local.vpn_n
  security_group_id = aws_security_group.vpn_service[0].id
  cidr_ipv4         = aws_subnet.vpn_site["workload"].cidr_block
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_network_acl_rule" "vpn_branch_request" {
  count          = local.vpn_n
  network_acl_id = aws_network_acl.tier["app"].id
  egress         = false
  rule_number    = 250
  protocol       = "6"
  rule_action    = "allow"
  cidr_block     = aws_subnet.vpn_site["workload"].cidr_block
  from_port      = 443
  to_port        = 443
}

resource "aws_network_acl_rule" "vpn_branch_reply" {
  count          = local.vpn_n
  network_acl_id = aws_network_acl.tier["app"].id
  egress         = true
  rule_number    = 250
  protocol       = "6"
  rule_action    = "allow"
  cidr_block     = aws_subnet.vpn_site["workload"].cidr_block
  from_port      = 1024
  to_port        = 65535
}

resource "aws_instance" "vpn_service" {
  count                       = local.vpn_n
  ami                         = local.app_ami
  instance_type               = "t3.micro"
  private_ip                  = local.vpn_service_ip
  subnet_id                   = aws_subnet.app["a"].id
  associate_public_ip_address = false
  vpc_security_group_ids      = [aws_security_group.vpn_service[0].id]
  metadata_options { http_tokens = "required" }
  root_block_device { encrypted = true }
  user_data = <<-BOOT
    #!/bin/bash
    set -eu
    umask 077
    install -d -m 755 /opt/depi-staff
    openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj '/CN=depi-staff-lab' -addext 'subjectAltName=IP:${local.vpn_service_ip}' -keyout /opt/depi-staff/key -out /opt/depi-staff/cert
    cat >/opt/depi-staff/service.py <<'PY'
    import os, ssl
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    class Health(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != '/health':
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header('Content-Length', '3')
            self.end_headers()
            self.wfile.write(b'ok\n')
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain('/opt/depi-staff/cert', os.path.join(os.environ['CREDENTIALS_DIRECTORY'], 'tlskey'))
    server = ThreadingHTTPServer(('${local.vpn_service_ip}', 443), Health)
    server.socket = ctx.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
    PY
    chmod 644 /opt/depi-staff/cert /opt/depi-staff/service.py
    cat >/etc/systemd/system/depi-staff.service <<'UNIT'
    [Unit]
    Description=Private HTTPS connectivity fixture
    After=network-online.target
    [Service]
    DynamicUser=yes
    LoadCredential=tlskey:/opt/depi-staff/key
    ExecStart=/usr/bin/python3 -I -B /opt/depi-staff/service.py
    AmbientCapabilities=CAP_NET_BIND_SERVICE
    CapabilityBoundingSet=CAP_NET_BIND_SERVICE
    NoNewPrivileges=yes
    ProtectSystem=strict
    Restart=on-failure
    [Install]
    WantedBy=multi-user.target
    UNIT
    chmod 644 /etc/systemd/system/depi-staff.service
    systemctl daemon-reload
    systemctl enable --now depi-staff.service
  BOOT
  tags      = { Name = "depi-private-vpn-service" }
}

resource "aws_security_group" "vpn_probe" {
  count       = local.vpn_n
  name_prefix = "depi-branch-probe-"
  vpc_id      = aws_vpc.vpn_site[0].id
}

resource "aws_vpc_security_group_egress_rule" "vpn_probe_https" {
  count             = local.vpn_n
  security_group_id = aws_security_group.vpn_probe[0].id
  cidr_ipv4         = local.vpn_service
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_instance" "vpn_branch_probe" {
  count                       = local.vpn_n
  ami                         = local.app_ami
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.vpn_site["workload"].id
  associate_public_ip_address = false
  vpc_security_group_ids      = [aws_security_group.vpn_probe[0].id]
  metadata_options { http_tokens = "required" }
  root_block_device { encrypted = true }
  tags = { Name = "depi-simulated-branch-client" }
}

# ---------------------------------------------------------------------------
# Automatic VPN credentials. Everything below is generated by Terraform so no
# manual certificate or key work is required.
# ---------------------------------------------------------------------------

# Two independent pre-shared keys, one per tunnel.
resource "random_password" "vpn_psk" {
  count   = local.vpn_n * 2
  length  = 32
  special = false
}

# Self-signed key material for the Client VPN endpoint.
resource "tls_private_key" "client_ca" {
  count     = local.vpn_n
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "client_ca" {
  count             = local.vpn_n
  private_key_pem   = tls_private_key.client_ca[0].private_key_pem
  is_ca_certificate = true

  validity_period_hours = 8760
  allowed_uses          = ["cert_signing", "crl_signing"]
  subject {
    common_name  = "DEPI Client VPN Root CA"
    organization = "DEPI Lab"
  }
}

resource "tls_private_key" "client_server" {
  count     = local.vpn_n
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "client_server" {
  count           = local.vpn_n
  private_key_pem = tls_private_key.client_server[0].private_key_pem
  subject {
    common_name  = "server.depi-lab.internal"
    organization = "DEPI Lab"
  }
}

resource "tls_locally_signed_cert" "client_server" {
  count                 = local.vpn_n
  cert_request_pem      = tls_cert_request.client_server[0].cert_request_pem
  ca_private_key_pem    = tls_private_key.client_ca[0].private_key_pem
  ca_cert_pem           = tls_self_signed_cert.client_ca[0].cert_pem
  validity_period_hours = 8760
  allowed_uses          = ["server_auth"]
}

resource "aws_acm_certificate" "client_ca" {
  count            = local.vpn_n
  private_key      = tls_private_key.client_ca[0].private_key_pem
  certificate_body = tls_self_signed_cert.client_ca[0].cert_pem
  tags             = { Name = "depi-client-vpn-ca" }
}

resource "aws_acm_certificate" "client_server" {
  count             = local.vpn_n
  private_key       = tls_private_key.client_server[0].private_key_pem
  certificate_body  = tls_locally_signed_cert.client_server[0].cert_pem
  certificate_chain = tls_self_signed_cert.client_ca[0].cert_pem
  tags              = { Name = "depi-client-vpn-server" }
}

locals {
  vpn_psk_tunnel1   = local.vpn_n > 0 ? random_password.vpn_psk[0].result : ""
  vpn_psk_tunnel2   = local.vpn_n > 0 ? random_password.vpn_psk[1].result : ""
  client_server_arn = local.vpn_n > 0 ? aws_acm_certificate.client_server[0].arn : var.client_server_cert_arn
  client_ca_arn     = local.vpn_n > 0 ? aws_acm_certificate.client_ca[0].arn : var.client_ca_cert_arn
}
