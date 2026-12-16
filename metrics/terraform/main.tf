# System Sentinel fleet metrics with Terraform.
#
# The resources themselves are defined once, in ../template.yaml (CloudFormation). Terraform zips
# the three Lambda functions, uploads them, deploys that template as a stack, and uploads the
# console's files. So Terraform, CloudFormation and setup-aws.sh all build the same thing.
#
#   cd metrics/terraform
#   terraform init
#   terraform apply -var region=af-south-1 -var ca_cert_file=mdm-issuing-ca.pem
#
# People are invited afterwards with setup-aws.sh (it reads the stack's outputs):
#   bash ../setup-aws.sh --region af-south-1 --stack system-sentinel --site-only --invite it-lead@example.com

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws     = { source = "hashicorp/aws", version = ">= 5.0" }
    archive = { source = "hashicorp/archive", version = ">= 2.4" }
  }
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile
}

data "aws_caller_identity" "me" {}

locals {
  root      = "${path.module}/.."
  functions = toset(["merge", "api", "auth"])
  types = {
    html = "text/html; charset=utf-8", js = "text/javascript; charset=utf-8", css = "text/css; charset=utf-8",
    json = "application/json", svg = "image/svg+xml", png = "image/png", ico = "image/x-icon", webmanifest = "application/manifest+json"
  }
}

# Where the Lambda code goes before CloudFormation picks it up.
resource "aws_s3_bucket" "deploy" {
  bucket        = "system-sentinel-tf-${data.aws_caller_identity.me.account_id}-${var.region}-${var.stack_name}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "deploy" {
  bucket                  = aws_s3_bucket.deploy.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "archive_file" "fn" {
  for_each         = local.functions
  type             = "zip"
  source_dir       = "${local.root}/lambda/${each.key}"
  output_path      = "${path.module}/.build/${each.key}.zip"
  excludes         = ["__pycache__/**"]
  output_file_mode = "0644"
}

resource "aws_s3_object" "fn" {
  for_each = local.functions
  bucket   = aws_s3_bucket.deploy.id
  key      = "${var.stack_name}/${each.key}-${data.archive_file.fn[each.key].output_md5}.zip"
  source   = data.archive_file.fn[each.key].output_path
}

# The template names each function's code as a folder (Code: lambda/api); point it at the zips.
locals {
  template = join("", [for line in split("\n", file("${local.root}/template.yaml")) :
    "${try(format("      Code: {S3Bucket: %s, S3Key: %s}", aws_s3_bucket.deploy.id,
    aws_s3_object.fn[regex("^      Code: lambda/(\\w+)$", line)[0]].key), line)}\n"])
}

# Sent by URL: the AWS provider's own YAML check refuses some valid CloudFormation (!Ref in a flow map).
resource "aws_s3_object" "template" {
  bucket  = aws_s3_bucket.deploy.id
  key     = "${var.stack_name}/template-${md5(local.template)}.yaml"
  content = local.template
}

resource "aws_cloudformation_stack" "sentinel" {
  name         = var.stack_name
  capabilities = ["CAPABILITY_IAM"]
  template_url = "https://${aws_s3_bucket.deploy.id}.s3.${var.region}.amazonaws.com/${aws_s3_object.template.key}"
  parameters = {
    CACertificate  = trimspace(file(var.ca_cert_file)) # CloudFormation drops the final newline
    MailFrom       = var.mail_from
    ConsoleDomain  = var.console_domain
    CertificateArn = var.certificate_arn
    TimeZone       = var.time_zone
    KeepDays       = var.keep_days
    RawDays        = var.raw_days
    NetDiagDays    = var.netdiag_days
    DatabaseName   = var.database_name
  }
  timeouts {
    create = "60m"
    update = "60m"
    delete = "60m"
  }
}

# The console: static files in the site bucket, behind CloudFront.
resource "aws_s3_object" "site" {
  for_each      = fileset("${local.root}/console", "**")
  bucket        = aws_cloudformation_stack.sentinel.outputs["SiteBucketName"]
  key           = each.value
  source        = "${local.root}/console/${each.value}"
  etag          = filemd5("${local.root}/console/${each.value}")
  content_type  = lookup(local.types, reverse(split(".", each.value))[0], "application/octet-stream")
  cache_control = "no-cache"
}

resource "aws_s3_object" "config" {
  bucket        = aws_cloudformation_stack.sentinel.outputs["SiteBucketName"]
  key           = "config.json"
  content       = jsonencode({ region = var.region, url = aws_cloudformation_stack.sentinel.outputs["ConsoleURL"] })
  content_type  = "application/json"
  cache_control = "no-cache"
}

# New console files reach people's browsers straight away.
resource "terraform_data" "invalidate" {
  triggers_replace = [for k, o in aws_s3_object.site : o.etag]
  provisioner "local-exec" {
    command = "aws cloudfront create-invalidation --distribution-id ${aws_cloudformation_stack.sentinel.outputs["DistributionId"]} --paths '/*' ${var.aws_profile == null ? "" : "--profile ${var.aws_profile}"} >/dev/null"
  }
}
