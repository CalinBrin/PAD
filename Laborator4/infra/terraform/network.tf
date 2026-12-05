# One VPC with one public subnet. The instances have public IPv4 addresses
# for their outbound traffic (packages, the Cassandra image), which avoids a
# NAT gateway (~35 $/month). Inbound from the internet: port 443 of the edge
# instance only (HTTPS, bearer token). No SSH port is open to the internet:
# SSH (deployments, administration) enters through an EC2 Instance Connect
# Endpoint, a tunnel opened by the AWS API for an IAM identity that has the
# right (ec2-instance-connect:OpenTunnel), and every key is valid 60 s.

resource "aws_vpc" "main" {
  cidr_block           = "10.40.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = var.project }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.project }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.40.0.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true
  tags                    = { Name = "${var.project}-public" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = { Name = "${var.project}-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# --- security groups: one per role, and one for the Instance Connect endpoint

resource "aws_security_group" "node" {
  for_each    = toset(["edge", "dw", "db"])
  name        = "${var.project}-${each.key}"
  description = "PAD Lab 4 ${each.key}"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-${each.key}" }
}

resource "aws_security_group" "eice" {
  name        = "${var.project}-eice"
  description = "PAD Lab 4 EC2 Instance Connect Endpoint"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-eice" }
}

locals {
  ingress = {
    edge_https = { sg = "edge", port = [443, 443], cidr = ["0.0.0.0/0"], from = null, what = "clients to the smart proxy (HTTPS, bearer token)" }
    dw_data    = { sg = "dw", port = [8000, 9002], cidr = [], from = "edge", what = "proxy to dw-1..3 (data 8000-8002, admin 9000-9002)" }
    db_cql     = { sg = "db", port = [9042, 9042], cidr = [], from = "dw", what = "dw replicas to Cassandra (CQL)" }
  }
}

resource "aws_vpc_security_group_ingress_rule" "rule" {
  for_each                     = local.ingress
  security_group_id            = aws_security_group.node[each.value.sg].id
  description                  = each.value.what
  ip_protocol                  = "tcp"
  from_port                    = each.value.port[0]
  to_port                      = each.value.port[1]
  cidr_ipv4                    = length(each.value.cidr) > 0 ? each.value.cidr[0] : null
  referenced_security_group_id = each.value.from == null ? null : aws_security_group.node[each.value.from].id
}

# SSH to every instance, only from the Instance Connect endpoint
resource "aws_vpc_security_group_ingress_rule" "ssh_from_eice" {
  for_each                     = aws_security_group.node
  security_group_id            = each.value.id
  description                  = "SSH through the EC2 Instance Connect Endpoint only"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.eice.id
}

resource "aws_vpc_security_group_egress_rule" "all" {
  for_each          = aws_security_group.node
  security_group_id = each.value.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_egress_rule" "eice_ssh" {
  for_each                     = aws_security_group.node
  security_group_id            = aws_security_group.eice.id
  description                  = "SSH to the ${each.key} instances"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = each.value.id
}

# The endpoint: free, one per VPC. The tunnels it opens come from its own
# address (preserve_client_ip = false), hence the rules above.
resource "aws_ec2_instance_connect_endpoint" "main" {
  subnet_id          = aws_subnet.public.id
  security_group_ids = [aws_security_group.eice.id]
  preserve_client_ip = false
  tags               = { Name = var.project }
}
