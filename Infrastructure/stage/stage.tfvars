region      = "us-west-2"
environment = "stage"
project     = "boutique-microservices"
owner       = "amazatic"

# --- Networking ---
vpc_name = "boutique-stage-vpc"
vpc_cidr = "10.10.0.0/16"

public_subnets = [
  { cidr = "10.10.1.0/24", az = "us-west-2a" },
  { cidr = "10.10.2.0/24", az = "us-west-2b" },
]

private_subnets = [
  { cidr = "10.10.11.0/24", az = "us-west-2a" },
  { cidr = "10.10.12.0/24", az = "us-west-2b" },
]

# --- EKS ---
cluster_name    = "boutique-stage"
cluster_version = "1.34"
node_group_name = "boutique-stage-ng"

instance_types = ["t3.large"]
capacity_type  = "ON_DEMAND"

desired_size = 1
min_size     = 1
max_size     = 2
disk_size    = 20

node_labels = {
  environment = "stage"
}

# Open for stage; tighten to office/VPN CIDRs for real use.
public_access_cidrs = ["0.0.0.0/0"]

# --- ECR (mutable tags are convenient in stage) ---
repositories = [
  "frontend",
  "gateway",
  "auth",
  "order-service",
  "orders",
  "product-service",
  "user-service",
  # devboard app
  "devboard-backend",
  "devboard-frontend",
]
ecr_image_tag_mutability = "MUTABLE"
ecr_force_delete         = true

# --- DNS / domain ---
# Domainless deploy: no ACM/Route53/ExternalDNS, and app/ArgoCD/Grafana are
# exposed over plain HTTP load balancers (AWS-generated hostnames, no TLS).
# To use a real domain later: set enable_dns = true and fill in domain +
# hosted_zone_name (an existing Route53 zone).
enable_dns       = false
domain           = ""
hosted_zone_name = ""

# --- Admin UIs ---
expose_admin_uis = true
# grafana_admin_password supplied via TF_VAR_grafana_admin_password (do not commit secrets)

# --- Logging: ship container logs to CloudWatch via Fluent Bit ---
# Flip to true to install the aws-for-fluent-bit DaemonSet; false = off (no log shipping).
enable_fluent_bit = false

# --- RDS (managed Postgres) ---
# Set enable_rds = true to have Terraform create the DB in private subnets,
# reachable only from the EKS nodes. Supply the password out-of-band:
#   export TF_VAR_rds_master_password='choose-a-strong-password'
# Reuse that same password in the app's AWS Secrets Manager DSN (POSTGRES_URL).
enable_rds              = true
rds_identifier          = "boutique-stage-db"
rds_db_name             = "postgres"
rds_engine_version      = "16"
rds_instance_class      = "db.t4g.micro"
rds_allocated_storage   = 20
rds_multi_az            = false
rds_master_username     = "postgres"
rds_deletion_protection = false
rds_skip_final_snapshot = true

# --- AWS Secrets Manager (app secret ESO syncs into the cluster) ---
# Placeholder keys with EMPTY values now; add the real values later (console/CLI).
# Terraform writes these once, then ignores drift so your edits are preserved.
enable_secrets_manager                  = true
secrets_manager_secret_name             = "boutique/app-secrets"
secrets_manager_recovery_window_in_days = 0
secrets_manager_values = {
  POSTGRES_DB       = ""
  POSTGRES_USER     = ""
  POSTGRES_PASSWORD = ""
  AUTH_DB_URL       = ""
  PRODUCTS_DB_URL   = ""
  ORDERS_DB_URL     = ""
  USERS_DB_URL      = ""
}
