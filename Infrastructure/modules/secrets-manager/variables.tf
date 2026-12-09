variable "name" {
  description = "Secret id / name in AWS Secrets Manager (e.g. boutique/app-secrets)"
  type        = string
}

variable "description" {
  description = "Human-readable description of the secret"
  type        = string
  default     = ""
}

variable "secret_values" {
  description = "Initial key/value pairs stored as JSON. Values may be empty placeholders now; fill the real values later. Terraform writes this ONCE and then ignores drift (see lifecycle), so later manual/console edits are preserved."
  type        = map(string)
  default     = {}
}

variable "kms_key_id" {
  description = "KMS key id/ARN to encrypt the secret. Null uses the AWS-managed aws/secretsmanager key."
  type        = string
  default     = null
}

variable "recovery_window_in_days" {
  description = "Days AWS retains the secret after deletion before permanent removal. 0 = delete immediately (handy in dev; set 7+ for prod)."
  type        = number
  default     = 7
}

variable "tags" {
  description = "Common tags"
  type        = map(string)
  default     = {}
}
