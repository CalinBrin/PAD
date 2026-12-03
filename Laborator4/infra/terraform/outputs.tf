output "url" {
  description = "public entry point: the smart proxy on the edge instance"
  value       = "http://${aws_instance.node["edge"].public_dns}"
}

output "artifacts_bucket" {
  description = "S3 bucket of the releases (scripts/deploy.sh)"
  value       = aws_s3_bucket.artifacts.bucket
}

output "instance_ids" {
  description = "node -> EC2 instance id (SSM targets)"
  value       = { for k, i in aws_instance.node : k => i.id }
}

output "github_deploy_role_arn" {
  description = "role assumed by GitHub Actions (put it in .github/workflows/lab4.yml, AWS_ROLE_ARN)"
  value       = aws_iam_role.github_deploy.arn
}

output "keyspace" {
  value = aws_keyspaces_keyspace.main.name
}

output "cache_endpoint" {
  value = aws_elasticache_replication_group.main.primary_endpoint_address
}
