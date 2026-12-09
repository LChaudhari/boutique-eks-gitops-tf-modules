variable "identifier" {
  description = "DB instance identifier (e.g. myapp-prod-db)"
  type        = string
}

variable "db_name" {
  description = "Name of the initial database created on the instance"
  type        = string
}

variable "engine" {
  description = "Database engine"
  type        = string
  default     = "postgres"
}

variable "engine_version" {
  description = "Engine major version (e.g. \"16\"). Leave as a major to get the latest minor."
  type        = string
  default     = "16"
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t4g.micro"
}

variable "allocated_storage" {
  description = "Initial storage in GiB"
  type        = number
  default     = 20
}

variable "max_allocated_storage" {
  description = "Upper bound for storage autoscaling in GiB. Set 0 to disable autoscaling."
  type        = number
  default     = 100
}

variable "master_username" {
  description = "Master username"
  type        = string
  default     = "postgres"
}

variable "master_password" {
  description = "Master password. Supply via TF_VAR_rds_master_password (do NOT commit). Reuse the same value in the app's AWS Secrets Manager DSN."
  type        = string
  sensitive   = true
}

variable "port" {
  description = "Database port"
  type        = number
  default     = 5432
}

variable "vpc_id" {
  description = "VPC the database lives in (the cluster VPC)"
  type        = string
}

variable "subnet_ids" {
  description = "Private subnet IDs for the DB subnet group (keeps the instance off the internet)"
  type        = list(string)
}

variable "allowed_security_group_ids" {
  description = "Security groups allowed inbound on the DB port (pass the EKS cluster security group so only cluster pods can connect)"
  type        = list(string)
}

variable "multi_az" {
  description = "Run a standby in a second AZ (recommended for prod)"
  type        = bool
  default     = false
}

variable "storage_encrypted" {
  description = "Encrypt storage at rest with KMS"
  type        = bool
  default     = true
}

variable "backup_retention_period" {
  description = "Days to retain automated backups"
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Block accidental deletion (recommended true for prod)"
  type        = bool
  default     = true
}

variable "skip_final_snapshot" {
  description = "Skip the final snapshot on destroy (true only for throwaway data)"
  type        = bool
  default     = false
}

variable "publicly_accessible" {
  description = "Give the instance a public endpoint (keep false)"
  type        = bool
  default     = false
}

variable "apply_immediately" {
  description = "Apply changes at once instead of the next maintenance window"
  type        = bool
  default     = false
}

variable "tags" {
  description = "Common tags"
  type        = map(string)
  default     = {}
}
