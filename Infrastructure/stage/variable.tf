variable "region" {
  description = "AWS region"
  type        = string
}

variable "environment" {
  description = "Environment name (stage)"
  type        = string
}

variable "project" {
  description = "Project name (used in tags)"
  type        = string
}

variable "owner" {
  description = "Owner tag value"
  type        = string
}

# --- Networking ---
variable "vpc_name" {
  description = "VPC name"
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block"
  type        = string
}

variable "public_subnets" {
  description = "Public subnets (cidr + az)"
  type = list(object({
    cidr = string
    az   = string
  }))
}

variable "private_subnets" {
  description = "Private subnets (cidr + az)"
  type = list(object({
    cidr = string
    az   = string
  }))
}

# --- EKS ---
variable "cluster_name" {
  description = "EKS cluster name"
  type        = string
}

variable "cluster_version" {
  description = "Kubernetes version"
  type        = string
}

variable "node_group_name" {
  description = "Node group name"
  type        = string
}

variable "instance_types" {
  description = "Worker node instance types"
  type        = list(string)
}

variable "capacity_type" {
  description = "ON_DEMAND or SPOT"
  type        = string
}

variable "desired_size" {
  description = "Desired node count"
  type        = number
}

variable "min_size" {
  description = "Minimum node count"
  type        = number
}

variable "max_size" {
  description = "Maximum node count"
  type        = number

  validation {
    condition     = var.max_size >= var.min_size && var.desired_size >= var.min_size && var.desired_size <= var.max_size
    error_message = "Require min_size <= desired_size <= max_size."
  }
}

variable "disk_size" {
  description = "Node disk size (GiB)"
  type        = number
}

variable "node_labels" {
  description = "Labels applied to the node group"
  type        = map(string)
}

variable "public_access_cidrs" {
  description = "CIDRs allowed to reach the public EKS API endpoint"
  type        = list(string)
}

# --- ECR ---
variable "repositories" {
  description = "ECR repository names"
  type        = list(string)
}

variable "ecr_image_tag_mutability" {
  description = "IMMUTABLE or MUTABLE"
  type        = string
}

variable "ecr_force_delete" {
  description = "Force-delete ECR repos that still contain images"
  type        = bool
}

# --- DNS / domain ---
variable "enable_dns" {
  description = "Use a real domain: create the ACM cert + Route53 records, run ExternalDNS, and serve app/ArgoCD/Grafana over HTTPS. Set false to deploy domainless (public HTTP load balancers, no TLS)."
  type        = bool
  default     = true
}

variable "domain" {
  description = "Domain the app is served at (also the ACM cert subject). Unused when enable_dns = false."
  type        = string
  default     = ""
}

variable "hosted_zone_name" {
  description = "Existing Route53 zone to write records into (parent zone if domain is a subdomain). Unused when enable_dns = false."
  type        = string
  default     = ""
}

# --- Platform add-ons / monitoring ---
variable "expose_admin_uis" {
  description = "Expose ArgoCD and Grafana via ALB Ingress subdomains"
  type        = bool
}

variable "enable_fluent_bit" {
  description = "Install aws-for-fluent-bit to ship container logs to CloudWatch Logs"
  type        = bool
  default     = false
}

# --- ArgoCD private-repo credential ---
variable "argocd_repo_url" {
  description = "HTTPS URL of the private config repo ArgoCD reads (must match helm/appset.yaml repoURL)"
  type        = string
  default     = "https://github.com/LChaudhari/boutique-eks-gitops-tf-modules.git"
}

variable "argocd_repo_username" {
  description = "Username for the ArgoCD repo credential (GitHub PAT: any non-empty value, e.g. the GitHub username)"
  type        = string
  default     = "LChaudhari"
}

variable "argocd_repo_password" {
  description = "Read token/PAT for the private config repo. Supply via TF_VAR_argocd_repo_password (do not commit)."
  type        = string
  sensitive   = true
  default     = ""
}

variable "grafana_admin_password" {
  description = "Grafana admin password (supply via TF_VAR_grafana_admin_password, not committed to tfvars)"
  type        = string
  sensitive   = true
}

# --- External Secrets Operator ---
variable "enable_external_secrets" {
  description = "Install External Secrets Operator + a ClusterSecretStore for AWS Secrets Manager"
  type        = bool
  default     = true
}

variable "cluster_secret_store_name" {
  description = "Name of the ClusterSecretStore (must match secretStoreRef.name in the app values)"
  type        = string
  default     = "aws-secretsmanager"
}

# --- RDS (optional managed Postgres) ---
variable "enable_rds" {
  description = "Create a managed RDS Postgres instance (modules/rds). Leave false for the in-cluster DB path."
  type        = bool
  default     = false
}

variable "rds_identifier" {
  description = "RDS instance identifier"
  type        = string
  default     = "app-db"
}

variable "rds_db_name" {
  description = "Initial database name created on the instance"
  type        = string
  default     = "appdb"
}

variable "rds_engine_version" {
  description = "Postgres major version"
  type        = string
  default     = "16"
}

variable "rds_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t4g.micro"
}

variable "rds_allocated_storage" {
  description = "Initial storage in GiB"
  type        = number
  default     = 20
}

variable "rds_multi_az" {
  description = "Run a standby in a second AZ (recommended for prod)"
  type        = bool
  default     = false
}

variable "rds_master_username" {
  description = "RDS master username"
  type        = string
  default     = "postgres"
}

variable "rds_master_password" {
  description = "RDS master password (supply via TF_VAR_rds_master_password, not committed). Only used when enable_rds = true."
  type        = string
  sensitive   = true
  default     = ""
}

variable "rds_deletion_protection" {
  description = "Block accidental deletion of the DB"
  type        = bool
  default     = true
}

variable "rds_skip_final_snapshot" {
  description = "Skip the final snapshot on destroy (true only for throwaway data)"
  type        = bool
  default     = false
}

# --- AWS Secrets Manager (optional app secret) ---
variable "enable_secrets_manager" {
  description = "Create an AWS Secrets Manager secret (modules/secrets-manager) for ESO to sync into the cluster."
  type        = bool
  default     = false
}

variable "secrets_manager_secret_name" {
  description = "Secret id/name (matches externalSecret.dataFrom.extract.key in the app values, e.g. boutique/app-secrets)"
  type        = string
  default     = "boutique/app-secrets"
}

variable "secrets_manager_description" {
  description = "Description for the secret"
  type        = string
  default     = "App secrets synced into the cluster by External Secrets Operator"
}

variable "secrets_manager_values" {
  description = "Initial key/value map (placeholder values OK; fill real values later). Terraform writes this once then ignores drift."
  type        = map(string)
  default     = {}
}

variable "secrets_manager_recovery_window_in_days" {
  description = "Deletion recovery window in days (0 = delete immediately)"
  type        = number
  default     = 7
}
