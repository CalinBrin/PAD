variable "region" {
  description = "AWS region (the Free plan allows only the region of its project)"
  type        = string
  default     = "eu-north-1"
}

variable "project" {
  description = "Name prefix and Project tag of every resource"
  type        = string
  default     = "pad-lab4"
}

variable "app_instance_type" {
  description = "EC2 type of edge and dw (Graviton, arm64: the binaries are built for linux/arm64; free-tier eligible)"
  type        = string
  default     = "t4g.micro"
}

variable "db_instance_type" {
  description = "EC2 type of the Cassandra instance (2 GB: a 512 MB heap plus swap; free-tier eligible)"
  type        = string
  default     = "t4g.small"
}

variable "ssh_cidrs" {
  description = "addresses allowed to SSH to the edge instance (deployments; keys are pushed for 60 s by EC2 Instance Connect)"
  type        = list(string)
  default     = ["0.0.0.0/0"] # GitHub-hosted runners have no fixed addresses
}

variable "github_repository" {
  description = "owner/name of the GitHub repository whose main branch may deploy (OIDC)"
  type        = string
  default     = "CalinBrin/PAD"
}

variable "github_immutable_subject" {
  description = "subject prefix when the repository uses GitHub immutable subject claims (gh api repos/<owner>/<repo>/actions/oidc/customization/sub); empty if it does not"
  type        = string
  default     = "repo:CalinBrin@204615760/PAD@1409236157"
}

variable "create_github_oidc_provider" {
  description = "false if the account already has the token.actions.githubusercontent.com OIDC provider"
  type        = bool
  default     = true
}

variable "budget_email" {
  description = "e-mail address of the budget alerts (empty: no budget)"
  type        = string
  default     = ""
}

variable "budget_limit_usd" {
  description = "monthly budget in USD (alerts at 50%, 80% and 100%, actual and forecast)"
  type        = number
  default     = 10
}

variable "source_seed_count" {
  description = "employees seeded by each source node"
  type        = number
  default     = 20
}
