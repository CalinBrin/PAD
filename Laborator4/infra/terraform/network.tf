# One VPC, two public subnets (two availability zones: ElastiCache wants a
# subnet group; the instances use the first one).
#
# The instances have public IPv4 addresses for their outbound traffic (S3,
# SSM, Keyspaces), which avoids a NAT gateway (~35 $/month). Inbound, only
# port 80 of the edge instance is open to the internet; everything else is
# allowed between security groups only. No SSH: administration goes through
# AWS Systems Manager (SSM), with the instance role.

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
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = true
  tags                    = { Name = "${var.project}-public-${local.azs[count.index]}" }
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
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# S3 through a gateway endpoint: free, and the release downloads stay in AWS.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.public.id]
  tags              = { Name = "${var.project}-s3" }
}

# --- security groups

resource "aws_security_group" "edge" {
  name        = "${var.project}-edge"
  description = "edge: the smart proxy (HTTP 80) open to the internet"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-edge" }
}

resource "aws_vpc_security_group_ingress_rule" "edge_http" {
  security_group_id = aws_security_group.edge.id
  description       = "clients -> smart proxy"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_security_group" "dw" {
  name        = "${var.project}-dw"
  description = "data warehouse replicas: reachable from the edge only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-dw" }
}

resource "aws_vpc_security_group_ingress_rule" "dw_from_edge" {
  security_group_id            = aws_security_group.dw.id
  description                  = "proxy -> dw replicas (8000-8001 data, 9000-9001 admin/faults)"
  referenced_security_group_id = aws_security_group.edge.id
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 9001
}

resource "aws_security_group" "cache" {
  name        = "${var.project}-cache"
  description = "ElastiCache: reachable from the edge (the proxy) only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-cache" }
}

resource "aws_vpc_security_group_ingress_rule" "cache_from_edge" {
  security_group_id            = aws_security_group.cache.id
  description                  = "proxy -> Valkey (TLS)"
  referenced_security_group_id = aws_security_group.edge.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}

# outbound: everything (S3, SSM, Keyspaces, ElastiCache, the other instances)
resource "aws_vpc_security_group_egress_rule" "all" {
  for_each = {
    edge  = aws_security_group.edge.id
    dw    = aws_security_group.dw.id
    cache = aws_security_group.cache.id
  }
  security_group_id = each.value
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
