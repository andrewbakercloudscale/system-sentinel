output "console_url" { value = aws_cloudformation_stack.sentinel.outputs["ConsoleURL"] }
output "bucket" { value = aws_cloudformation_stack.sentinel.outputs["BucketName"] }
output "trust_anchor_arn" { value = aws_cloudformation_stack.sentinel.outputs["TrustAnchorArn"] }
output "profile_arn" { value = aws_cloudformation_stack.sentinel.outputs["ProfileArn"] }
output "role_arn" { value = aws_cloudformation_stack.sentinel.outputs["RoleArn"] }
output "cloudfront_domain" { value = aws_cloudformation_stack.sentinel.outputs["CloudFrontDomain"] }
output "mail_dkim" { value = lookup(aws_cloudformation_stack.sentinel.outputs, "MailDkim", "") }
