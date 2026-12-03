# --- instance roles (no access keys on the instances: the SDKs and the AWS
# CLI take short-lived credentials from the instance metadata service)

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# read the release binaries
data "aws_iam_policy_document" "read_releases" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/releases/*"]
  }
}

# the warehouse replicas: read and write the keyspace (SigV4), and read the
# system keyspaces the driver queries when it connects
data "aws_iam_policy_document" "keyspaces" {
  statement {
    actions = ["cassandra:Select", "cassandra:Modify"]
    resources = [
      "arn:aws:cassandra:${var.region}:${data.aws_caller_identity.me.account_id}:/keyspace/${aws_keyspaces_keyspace.main.name}/",
      "arn:aws:cassandra:${var.region}:${data.aws_caller_identity.me.account_id}:/keyspace/${aws_keyspaces_keyspace.main.name}/table/*",
    ]
  }
  statement {
    actions   = ["cassandra:Select"]
    resources = ["arn:aws:cassandra:${var.region}:${data.aws_caller_identity.me.account_id}:/keyspace/system*"]
  }
}

resource "aws_iam_role" "instance" {
  for_each           = toset(["edge", "dw"])
  name               = "${var.project}-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# Systems Manager: Run Command (deployments) and Session Manager (a shell
# without SSH)
resource "aws_iam_role_policy_attachment" "ssm" {
  for_each   = aws_iam_role.instance
  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "read_releases" {
  for_each = aws_iam_role.instance
  name     = "read-releases"
  role     = each.value.id
  policy   = data.aws_iam_policy_document.read_releases.json
}

resource "aws_iam_role_policy" "keyspaces" {
  name   = "keyspaces"
  role   = aws_iam_role.instance["dw"].id
  policy = data.aws_iam_policy_document.keyspaces.json
}

resource "aws_iam_instance_profile" "instance" {
  for_each = aws_iam_role.instance
  name     = each.value.name
  role     = each.value.name
}

# --- GitHub Actions (CD): OpenID Connect, no secret stored in GitHub. Only a
# workflow running on the main branch of var.github_repository can take the
# role, and the role can only upload releases and run the deploy command on
# the 3 instances of this project.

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
      values   = ["repo:${var.github_repository}:ref:refs/heads/main"]
    }
  }
}

data "aws_iam_policy_document" "github_deploy" {
  statement {
    sid       = "UploadReleases"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/releases/*"]
  }
  statement {
    sid     = "RunDeployCommand"
    actions = ["ssm:SendCommand"]
    resources = concat(
      [for i in aws_instance.node : i.arn],
      ["arn:aws:ssm:${var.region}::document/AWS-RunShellScript"],
    )
  }
  statement {
    sid       = "FollowCommands"
    actions   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations", "ec2:DescribeInstances"]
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
