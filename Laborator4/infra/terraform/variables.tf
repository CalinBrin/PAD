variable "region" {
  description = "AWS region"
  type        = string
  default     = "eu-central-1"
}

variable "project" {
  description = "Name prefix and Project tag of every resource"
  type        = string
  default     = "pad-lab4"
}

variable "instance_type" {
  description = "EC2 type of the 3 instances (Graviton, arm64: the binaries are built for linux/arm64)"
  type        = string
  default     = "t4g.micro"
}

variable "cache_node_type" {
  description = "ElastiCache node type"
  type        = string
  default     = "cache.t4g.micro"
}

variable "github_repository" {
  description = "owner/name of the GitHub repository whose main branch may deploy (OIDC)"
  type        = string
  default     = "CalinBrin/PAD"
}

variable "create_github_oidc_provider" {
  description = "false if the account already has the token.actions.githubusercontent.com OIDC provider"
  type        = bool
  default     = true
}

variable "budget_email" {
  description = "e-mail address of the budget alerts"
  type        = string
}

variable "budget_limit_usd" {
  description = "monthly budget in USD (alerts at 50%, 80% and 100%, actual and forecast)"
  type        = number
  default     = 10
}

variable "release" {
  description = "release installed at the first boot if the bucket already holds it (normally empty: CI/CD or scripts/deploy.sh install the release)"
  type        = string
  default     = ""
}

variable "source_seed_count" {
  description = "employees seeded by each source node"
  type        = number
  default     = 20
}
