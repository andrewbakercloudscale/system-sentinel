variable "region" {
  description = "AWS region for everything except the console's certificate (for example af-south-1)"
  type        = string
}

variable "aws_profile" {
  description = "AWS CLI profile; null uses the usual credentials"
  type        = string
  default     = null
}

variable "stack_name" {
  description = "Name of the CloudFormation stack"
  type        = string
  default     = "system-sentinel"
}

variable "ca_cert_file" {
  description = "PEM of the authority that issues the Macs' certificates (your MDM's issuing CA): public certificate only"
  type        = string
}

variable "mail_from" {
  description = "Address the 6-digit sign-in codes come from; empty means passkeys and invite links only"
  type        = string
  default     = ""
}

variable "console_domain" {
  description = "Optional name for the console, for example sentinel.example.com; empty uses the CloudFront address"
  type        = string
  default     = ""
}

variable "certificate_arn" {
  description = "ACM certificate in us-east-1 for console_domain"
  type        = string
  default     = ""
}

variable "time_zone" {
  description = "Time zone the console shows hours in"
  type        = string
  default     = "Africa/Johannesburg"
}

variable "keep_days" {
  description = "Days to keep the reports the console reads (760 = two years)"
  type        = number
  default     = 760
}

variable "raw_days" {
  description = "Days to keep each Mac's own uploads once merged"
  type        = number
  default     = 7
}

variable "netdiag_days" {
  description = "Days to keep the network checks people run on their Macs (\"Diagnose my network\", netdiag/ in the bucket)"
  type        = number
  default     = 90
}

variable "database_name" {
  description = "Athena database; unique per account and region (change it for a second installation)"
  type        = string
  default     = "system_sentinel"
}
