# Amazon Keyspaces (managed, Cassandra-compatible) replaces the 3 Cassandra
# containers of Lab 3 (ADR 0102). Same tables as store.Schema, minus the SAI
# index (Keyspaces has no secondary indexes: the change feed scans, which is
# fine at this size). On-demand capacity: paid per request, nothing when idle.
# Keyspaces itself keeps 3 copies in 3 availability zones.

resource "aws_keyspaces_keyspace" "main" {
  name = replace(var.project, "-", "_") # pad_lab4
}

resource "aws_keyspaces_table" "employees" {
  keyspace_name = aws_keyspaces_keyspace.main.name
  table_name    = "employees"

  schema_definition {
    dynamic "column" {
      for_each = {
        id         = "text"
        name       = "text"
        department = "text"
        position   = "text"
        email      = "text"
        salary     = "bigint"
        version    = "bigint"
        updated_at = "timestamp"
        updated_by = "text"
        source_rev = "bigint"
      }
      content {
        name = column.key
        type = column.value
      }
    }
    partition_key { name = "id" }
  }

  capacity_specification { throughput_mode = "PAY_PER_REQUEST" }
}

# answers of POST requests sent with an Idempotency-Key, kept 24 h
resource "aws_keyspaces_table" "idempotency" {
  keyspace_name = aws_keyspaces_keyspace.main.name
  table_name    = "idempotency"

  schema_definition {
    dynamic "column" {
      for_each = {
        key          = "text"
        request_hash = "text"
        status       = "int"
        employee     = "text"
      }
      content {
        name = column.key
        type = column.value
      }
    }
    partition_key { name = "key" }
  }

  capacity_specification { throughput_mode = "PAY_PER_REQUEST" }
  ttl { status = "ENABLED" }
  default_time_to_live = 86400
}
