# Amazon ElastiCache for Valkey (Redis-compatible) replaces the Redis
# container: the cache of the proxy and the registry of the smart proxy.
#
# One node, cluster mode disabled: the cache reads its generation counters
# with one MGET over several keys, which a cluster (and ElastiCache
# Serverless, always clustered) would reject with CROSSSLOT (ADR 0102).
# Encryption in transit: the proxy connects with TLS (REDIS_TLS=true).

resource "aws_elasticache_subnet_group" "main" {
  name       = var.project
  subnet_ids = aws_subnet.public[*].id
}

resource "aws_elasticache_replication_group" "main" {
  replication_group_id = var.project
  description          = "PAD Lab 4: proxy cache and client registry"
  engine               = "valkey"
  engine_version       = "8.0"
  node_type            = var.cache_node_type
  num_cache_clusters   = 1
  port                 = 6379

  subnet_group_name          = aws_elasticache_subnet_group.main.name
  security_group_ids         = [aws_security_group.cache.id]
  transit_encryption_enabled = true
  at_rest_encryption_enabled = true

  automatic_failover_enabled = false # one node: nothing to fail over to
  snapshot_retention_limit   = 0     # a cache: nothing to back up
  apply_immediately          = true
}
