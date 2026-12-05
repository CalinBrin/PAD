# 4 EC2 instances (Amazon Linux 2023, arm64, free-tier eligible types), each
# configured entirely by cloud-init at its first boot
# (files/cloud-init.sh.tftpl): a system user, one systemd unit per service
# (pad@<service>), the environment of each service and the deploy command
# (files/pad-deploy.sh). The services run as plain binaries; scripts/deploy.sh
# (or the CD job) copies a release over SSH and runs pad-deploy.
#
#   edge  10.40.0.10  smart proxy (public HTTPS :443, bearer token), Redis, broker of Lab 1, ingest, 3 source nodes
#   dw-a  10.40.0.11  dw-1 (:8000), dw-2 (:8001)
#   dw-b  10.40.0.12  dw-3 (:8000)
#   db    10.40.0.13  Cassandra 5 (one node, Docker container, systemd)
#
# Fixed private addresses: the configuration of each instance names the
# others without a dependency between the instances.

data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

locals {
  ip = { edge = "10.40.0.10", "dw-a" = "10.40.0.11", "dw-b" = "10.40.0.12", db = "10.40.0.13" }

  role = { edge = "edge", "dw-a" = "dw", "dw-b" = "dw", db = "db" }

  common_env = { LOG_FORMAT = "json" }

  dw_env = merge(local.common_env, {
    DW_STORE              = "cassandra"
    CASSANDRA_HOSTS       = local.ip.db
    CASSANDRA_KEYSPACE    = "pad_lab4"
    CASSANDRA_CONSISTENCY = "QUORUM" # one node, replication factor 1: QUORUM = that node
    CASSANDRA_RF          = "1"
    CASSANDRA_TIMEOUT     = "3s"
    DW_STORE_TIMEOUT      = "3s"
  })

  source_env = merge(local.common_env, {
    PROXY_URL            = "http://127.0.0.1:80"
    SOURCE_SEED_COUNT    = tostring(var.source_seed_count)
    SOURCE_POLL_INTERVAL = "2s"
  })

  # node -> ordered list of services (restarted one after the other).
  # health: URL answering when the service is up; versioned: it answers
  # GET /version with the build (the deploy checks the release).
  services = {
    edge = [
      { name = "broker", bin = "broker", health = "http://127.0.0.1:8091/stats", versioned = false,
        args = "-listen 127.0.0.1:7000 -admin 127.0.0.1:8091 -data /var/lib/pad/broker -queues employees:warehouse -ack-timeout 30s -max-attempts 8 -retry-base 500ms",
      env = local.common_env },
      { name = "proxy", bin = "proxy", health = "http://127.0.0.1:8081/version", versioned = true, args = "",
        env = merge(local.common_env, {
          PROXY_ID            = "edge"
          PROXY_TLS_LISTEN    = ":443" # public: HTTPS only, every request with the bearer token
          PROXY_TLS_CERT      = "/etc/pad/tls/server.crt"
          PROXY_TLS_KEY       = "/etc/pad/tls/server.key"
          PROXY_REQUIRE_TOKEN = "true"         # PROXY_TOKEN comes from /etc/pad/security.env (pad-secrets)
          PROXY_LISTEN        = "127.0.0.1:80" # plain HTTP for ingest and the source nodes, on this instance only
          PROXY_ADMIN_LISTEN  = "127.0.0.1:8081"
          PROXY_BACKENDS      = "dw-1=http://${local.ip["dw-a"]}:8000,dw-2=http://${local.ip["dw-a"]}:8001,dw-3=http://${local.ip["dw-b"]}:8000"
          REDIS_ADDR          = "127.0.0.1:6379"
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
    db = []
  }

  # dw-a creates the Cassandra schema (datawarehouse -migrate) before its
  # replicas restart; the statements are idempotent
  migrate = { edge = "", "dw-a" = "dw-1", "dw-b" = "", db = "" }

  # file path -> content, written by cloud-init on each node
  node_files = {
    for node, svcs in local.services : node => merge(
      {
        "/etc/pad/node.env" = join("\n", [
          "PAD_NODE=${node}",
          "PAD_SERVICES=\"${join(" ", [for s in svcs : s.name])}\"",
          "PAD_MIGRATE=${local.migrate[node]}",
          "",
        ])
        "/etc/systemd/system/pad@.service" = file("${path.module}/files/pad@.service")
        "/usr/local/bin/pad-deploy"        = file("${path.module}/files/pad-deploy.sh")
      },
      node == "db" ? { "/etc/systemd/system/pad-cassandra.service" = file("${path.module}/files/pad-cassandra.service") } : {},
      node == "edge" ? {
        "/usr/local/bin/pad-secrets"              = file("${path.module}/files/pad-secrets.sh")
        "/etc/systemd/system/pad-secrets.service" = file("${path.module}/files/pad-secrets.service")
      } : {},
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
  instance_type          = each.key == "db" ? var.db_instance_type : var.app_instance_type
  subnet_id              = aws_subnet.public.id
  private_ip             = each.value
  vpc_security_group_ids = [aws_security_group.node[local.role[each.key]].id]

  # gzip: AWS accepts at most 16 KB of user data (cloud-init unpacks it)
  user_data_base64 = base64gzip(templatefile("${path.module}/files/cloud-init.sh.tftpl", {
    node  = each.key
    role  = local.role[each.key]
    files = { for p, c in local.node_files[each.key] : p => base64encode(c) }
  }))
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required" # IMDSv2 only
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = each.key == "db" ? 16 : 8
    encrypted   = true
  }

  tags = { Name = "${var.project}-${each.key}", Node = each.key }

  lifecycle {
    # user_data runs at the first boot only; later changes of the unit and of
    # pad-deploy reach the instances with each release (deploy/ in the archive),
    # and a newer AMI does not replace running instances
    ignore_changes = [ami, user_data, user_data_base64]
  }
}
