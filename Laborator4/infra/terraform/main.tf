# PAD Lab 4: the Lab 3 system in AWS (eu-central-1).
#
#   terraform init
#   terraform apply   -var budget_email=<you@example.com>   (~5 min; ElastiCache is the slowest)
#   terraform destroy                                        (deletes everything: stops the costs)
#
# What is created (see docs/diagrams/architecture.md):
#   network.tf     VPC, 2 public subnets, security groups
#   compute.tf     3 EC2 instances (edge, dw-a, dw-b) configured by cloud-init
#   elasticache.tf Valkey (Redis-compatible) instead of the Redis container
#   keyspaces.tf   Amazon Keyspaces instead of the 3 Cassandra containers
#   artifacts.tf   S3 bucket with the release binaries
#   iam.tf         instance role (SSM, S3 read, Keyspaces) and the GitHub Actions role (OIDC)
#   budget.tf      monthly budget with e-mail alerts

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "me" {}
data "aws_availability_zones" "available" { state = "available" }

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}
