# 3 EC2 instances (Amazon Linux 2023, arm64), each configured entirely by
# cloud-init at its first boot (files/cloud-init.sh.tftpl): a system user,
# one systemd unit per service (pad@<service>), the environment of each
# service and the deploy command (files/pad-deploy.sh). No Docker on the
# instances: the services run as plain binaries, as in a VM migration.
#
#   edge  10.40.0.10  proxy (public :80), broker of Lab 1, ingest, 3 source nodes
#   dw-a  10.40.0.11  dw-1 (:8000), dw-2 (:8001)
#   dw-b  10.40.0.12  dw-3 (:8000)
#
# Fixed private addresses: the proxy configuration names the replicas
# without a dependency between the instances.

data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

locals {
  ip = { edge = "10.40.0.10", "dw-a" = "10.40.0.11", "dw-b" = "10.40.0.12" }

  common_env = {
    LOG_FORMAT = "json"
    AWS_REGION = var.region
  }

  dw_env = merge(local.common_env, {
    DW_STORE           = "keyspaces"
    CASSANDRA_KEYSPACE = aws_keyspaces_keyspace.main.name
    CASSANDRA_TIMEOUT  = "3s"
    DW_STORE_TIMEOUT   = "3s"
  })

  source_env = merge(local.common_env, {
    PROXY_URL            = "http://127.0.0.1:80"
    SOURCE_SEED_COUNT    = tostring(var.source_seed_count)
    SOURCE_POLL_INTERVAL = "2s"
  })

  # node -> ordered list of services (deployed one after the other).
  # PAD_HEALTH: URL answering when the service is up; PAD_VERSIONED: it
  # answers GET /version with the build (the deploy checks the release).
  services = {
    edge = [
      { name = "broker", bin = "broker", health = "http://127.0.0.1:8091/stats", versioned = false,
        args = "-listen 127.0.0.1:7000 -admin 127.0.0.1:8091 -data /var/lib/pad/broker -queues employees:warehouse -ack-timeout 30s -max-attempts 8 -retry-base 500ms",
      env = local.common_env },
      { name = "proxy", bin = "proxy", health = "http://127.0.0.1:8081/version", versioned = true, args = "",
        env = merge(local.common_env, {
          PROXY_ID           = "edge"
          PROXY_LISTEN       = ":80"
          PROXY_ADMIN_LISTEN = "127.0.0.1:8081"
          PROXY_BACKENDS     = "dw-1=http://${local.ip["dw-a"]}:8000,dw-2=http://${local.ip["dw-a"]}:8001,dw-3=http://${local.ip["dw-b"]}:8000"
          REDIS_ADDR         = "${aws_elasticache_replication_group.main.primary_endpoint_address}:6379"
          REDIS_TLS          = "true"
          REDIS_TIMEOUT      = "500ms"
      }) },
      { name = "ingest", bin = "ingest", health = "", versioned = false, args = "",
      env = merge(local.common_env, { BROKER_ADDR = "127.0.0.1:7000", PROXY_URL = "http://127.0.0.1:80", INGEST_NAME = "ingest-1" }) },
      { name = "source-json", bin = "source-node", health = "", versioned = false, args = "",
      env = merge(local.source_env, { NODE_NAME = "source-json", NODE_FORMAT = "json", SOURCE_ID_PREFIX = "emp-j", SOURCE_DATA_DIR = "/var/lib/pad/source-json" }) },
      { name = "source-xml", bin = "source-node", health = "", versioned = false, args = "",
      env = merge(local.source_env, { NODE_NAME = "source-xml", NODE_FORMAT = "xml", SOURCE_ID_PREFIX = "emp-x", SOURCE_DATA_DIR = "/var/lib/pad/source-xml" }) },
      { name = "source-broker", bin = "source-node", health = "", versioned = false, args = "",
        env = merge(local.source_env, { NODE_NAME = "source-broker", NODE_FORMAT = "json", SOURCE_ID_PREFIX = "emp-b", SOURCE_DATA_DIR = "/var/lib/pad/source-broker",
      SOURCE_PUBLISH = "broker", BROKER_ADDR = "127.0.0.1:7000" }) },
    ]
    "dw-a" = [
      { name = "dw-1", bin = "datawarehouse", health = "http://127.0.0.1:8000/version", versioned = true, args = "",
      env = merge(local.dw_env, { DW_NODE_NAME = "dw-1", DW_LISTEN = ":8000", DW_ADMIN_LISTEN = ":9000" }) },
      { name = "dw-2", bin = "datawarehouse", health = "http://127.0.0.1:8001/version", versioned = true, args = "",
      env = merge(local.dw_env, { DW_NODE_NAME = "dw-2", DW_LISTEN = ":8001", DW_ADMIN_LISTEN = ":9001" }) },
    ]
    "dw-b" = [
      { name = "dw-3", bin = "datawarehouse", health = "http://127.0.0.1:8000/version", versioned = true, args = "",
      env = merge(local.dw_env, { DW_NODE_NAME = "dw-3", DW_LISTEN = ":8000", DW_ADMIN_LISTEN = ":9000" }) },
    ]
  }

  # file path -> content, written by cloud-init on each node
  node_files = {
    for node, svcs in local.services : node => merge(
      {
        "/etc/pad/node.env" = join("\n", [
          "PAD_NODE=${node}",
          "PAD_BUCKET=${aws_s3_bucket.artifacts.bucket}",
          "PAD_SERVICES=\"${join(" ", [for s in svcs : s.name])}\"",
          "AWS_REGION=${var.region}",
          "",
        ])
        "/etc/systemd/system/pad@.service" = file("${path.module}/files/pad@.service")
        "/usr/local/bin/pad-deploy"        = file("${path.module}/files/pad-deploy.sh")
      },
      {
        for s in svcs : "/etc/pad/${s.name}.env" => join("\n", concat(
          [
            "PAD_BIN=${s.bin}",
            "PAD_ARGS=${s.args}",
            "PAD_HEALTH=${s.health}",
            "PAD_VERSIONED=${s.versioned}",
          ],
          [for k in sort(keys(s.env)) : "${k}=${s.env[k]}"],
          [""],
        ))
      },
    )
  }
}

resource "aws_instance" "node" {
  for_each = local.ip

  ami                    = data.aws_ssm_parameter.al2023_arm64.insecure_value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public[0].id
  private_ip             = each.value
  vpc_security_group_ids = [each.key == "edge" ? aws_security_group.edge.id : aws_security_group.dw.id]
  iam_instance_profile   = aws_iam_instance_profile.instance[each.key == "edge" ? "edge" : "dw"].name

  user_data = templatefile("${path.module}/files/cloud-init.sh.tftpl", {
    files   = { for p, c in local.node_files[each.key] : p => base64encode(c) }
    release = var.release
  })
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required" # IMDSv2 only
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 8
    encrypted   = true
  }

  tags = { Name = "${var.project}-${each.key}", Node = each.key }

  lifecycle {
    ignore_changes = [ami] # a newer AMI does not replace running instances
  }

  # the replicas need their database and the proxy its cache at start
  depends_on = [aws_keyspaces_table.employees, aws_keyspaces_table.idempotency, aws_elasticache_replication_group.main]
}
