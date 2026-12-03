# Release binaries: s3://<bucket>/releases/<git sha>/pad-linux-arm64.tar.gz
# (+ .sha256), uploaded by scripts/deploy.sh or by the CD job. The instances
# read them through the S3 gateway endpoint; nothing here is public.

resource "aws_s3_bucket" "artifacts" {
  # deterministic name: the deploy (CI or scripts/deploy.sh) derives it from
  # the account id, without reading the Terraform state
  bucket        = "${var.project}-artifacts-${data.aws_caller_identity.me.account_id}"
  force_destroy = true # `terraform destroy` empties it
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket                  = aws_s3_bucket.artifacts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id
  rule {
    id     = "old-releases"
    status = "Enabled"
    filter { prefix = "releases/" }
    expiration { days = 30 }
  }
}
