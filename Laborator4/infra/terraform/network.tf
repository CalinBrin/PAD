# One VPC with one public subnet. The instances have public IPv4 addresses
# for their outbound traffic (packages, the Cassandra image), which avoids a
# NAT gateway (~35 $/month). Inbound from the internet: port 80 (clients) and
# 22 (deployments) of the edge instance only. dw and db accept connections
# from the other security groups of the system only; SSH to them goes
# through edge (jump host).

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

# --- security groups: one per role

resource "aws_security_group" "node" {
  for_each    = toset(["edge", "dw", "db"])
  name        = "${var.project}-${each.key}"
  description = "PAD Lab 4 ${each.key}"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-${each.key}" }
}

locals {
  ingress = {
    edge_http = { sg = "edge", port = [80, 80], cidr = ["0.0.0.0/0"], from = null, what = "clients to the smart proxy" }
    dw_data   = { sg = "dw", port = [8000, 9002], cidr = [], from = "edge", what = "proxy to dw-1..3 (data 8000-8002, admin 9000-9002)" }
    dw_ssh    = { sg = "dw", port = [22, 22], cidr = [], from = "edge", what = "SSH through edge (deployments)" }
    db_cql    = { sg = "db", port = [9042, 9042], cidr = [], from = "dw", what = "dw replicas to Cassandra (CQL)" }
    db_ssh    = { sg = "db", port = [22, 22], cidr = [], from = "edge", what = "SSH through edge (administration)" }
  }
  ssh_rules = { for i, c in var.ssh_cidrs : "edge_ssh_${i}" => c }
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

resource "aws_vpc_security_group_ingress_rule" "edge_ssh" {
  for_each          = local.ssh_rules
  security_group_id = aws_security_group.node["edge"].id
  description       = "deployments (EC2 Instance Connect keys, valid 60 s)"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "all" {
  for_each          = aws_security_group.node
  security_group_id = each.value.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
