output "url" {
  description = "public entry point: the smart proxy on the edge instance (HTTPS, bearer token: scripts/creds.sh)"
  value       = "https://${aws_instance.node["edge"].public_dns}"
}

output "edge_public_ip" {
  description = "public address of the edge instance (changes at every start)"
  value       = aws_instance.node["edge"].public_ip
}

output "instances" {
  description = "node -> instance id and private address"
  value       = { for k, i in aws_instance.node : k => { id = i.id, private_ip = i.private_ip } }
}

output "github_deploy_role_arn" {
  description = "role assumed by GitHub Actions (AWS_ROLE_ARN in .github/workflows/lab4.yml)"
  value       = aws_iam_role.github_deploy.arn
}

output "instance_connect_endpoint" {
  description = "SSH to the instances goes through this endpoint (no SSH port open to the internet)"
  value       = aws_ec2_instance_connect_endpoint.main.id
}
