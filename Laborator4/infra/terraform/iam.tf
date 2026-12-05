# GitHub Actions (CD) deploys through OpenID Connect: no AWS secret is stored
# in GitHub. Only a workflow running on the main branch of
# var.github_repository can take the role, and the role can only find the
# instances of this project, push a temporary SSH key (valid 60 s) to them
# for the user ec2-user and open an SSH tunnel (port 22 only) through the
# Instance Connect endpoint of the project (EC2 Instance Connect).

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  github_oidc_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

data "aws_iam_policy_document" "github_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      # the classic subject, and the immutable one (owner and repository ids)
      # that CalinBrin/PAD uses: GitHub sends one or the other
      values = compact([
        "repo:${var.github_repository}:ref:refs/heads/main",
        var.github_immutable_subject == "" ? "" : "${var.github_immutable_subject}:ref:refs/heads/main",
      ])
    }
  }
}

data "aws_iam_policy_document" "github_deploy" {
  statement {
    sid       = "PushTemporarySshKey"
    actions   = ["ec2-instance-connect:SendSSHPublicKey"]
    resources = [for i in aws_instance.node : i.arn]
    condition {
      test     = "StringEquals"
      variable = "ec2:osuser"
      values   = ["ec2-user"]
    }
  }
  statement {
    sid       = "TunnelToSsh"
    actions   = ["ec2-instance-connect:OpenTunnel"]
    resources = [aws_ec2_instance_connect_endpoint.main.arn]
    condition {
      test     = "NumericEquals"
      variable = "ec2-instance-connect:remotePort"
      values   = ["22"]
    }
  }
  statement {
    sid       = "FindInstances"
    actions   = ["ec2:DescribeInstances", "ec2:DescribeInstanceConnectEndpoints"]
    resources = ["*"]
  }
}

resource "aws_iam_role" "github_deploy" {
  name                 = "${var.project}-github-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_assume.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "github_deploy" {
  name   = "deploy"
  role   = aws_iam_role.github_deploy.id
  policy = data.aws_iam_policy_document.github_deploy.json
}
