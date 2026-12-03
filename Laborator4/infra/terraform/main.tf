# PAD Lab 4: the Lab 3 system on AWS virtual machines (eu-north-1).
#
#   terraform init
#   terraform apply      (~2 min; then scripts/deploy.sh installs the application)
#   terraform destroy    (deletes everything: no more costs)
#
# Only services available on the AWS Free plan are used: EC2, VPC, IAM,
# EC2 Instance Connect (and Budgets). What is created:
#   network.tf  VPC, public subnet, internet gateway, security groups
#   compute.tf  3 EC2 instances configured by cloud-init:
#                 edge  smart proxy (public :80), Redis, broker of Lab 1, ingest, source nodes
#                 dw    the 3 data warehouse replicas
#                 db    Cassandra
#   iam.tf      the role GitHub Actions takes to deploy (OIDC, no stored secret)
#   budget.tf   optional monthly budget with e-mail alerts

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
