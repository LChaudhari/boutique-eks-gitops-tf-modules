region      = "us-west-2"
environment = "prod"
project     = "boutique-microservices"
owner       = "platform-team"

# --- Networking ---
vpc_name = "boutique-prod-vpc"
vpc_cidr = "10.20.0.0/16"

public_subnets = [
  { cidr = "10.20.1.0/24", az = "us-west-2a" },
  { cidr = "10.20.2.0/24", az = "us-west-2b" },
]

private_subnets = [
  { cidr = "10.20.11.0/24", az = "us-west-2a" },
  { cidr = "10.20.12.0/24", az = "us-west-2b" },
]

# --- EKS ---
cluster_name    = "boutique-prod"
cluster_version = "1.34"
node_group_name = "boutique-prod-ng"

instance_types = ["t3.large"]
capacity_type  = "ON_DEMAND"

desired_size = 3
min_size     = 3
max_size     = 6
disk_size    = 50

node_labels = {
  environment = "prod"
}

# IMPORTANT: restrict to your office/VPN egress CIDRs for prod.
public_access_cidrs = ["0.0.0.0/0"]

# --- ECR (immutable + no force delete for prod) ---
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
ecr_image_tag_mutability = "IMMUTABLE"
ecr_force_delete         = false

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
enable_rds              = false
rds_identifier          = "myapp-prod-db"
rds_db_name             = "myapp"
rds_engine_version      = "16"
rds_instance_class      = "db.t4g.micro"
rds_allocated_storage   = 20
rds_multi_az            = true
rds_master_username     = "myapp"
rds_deletion_protection = true
rds_skip_final_snapshot = false

# --- AWS Secrets Manager (app secret ESO syncs into the cluster) ---
# Placeholder keys with EMPTY values now; add the real values later (console/CLI).
# Terraform writes these once, then ignores drift so your edits are preserved.
# For RDS the *_DB_URL values use the RDS endpoint, e.g.
#   postgresql://<user>:<pw>@<rds-endpoint>:5432/auth_db
enable_secrets_manager                  = true
secrets_manager_secret_name             = "boutique/app-secrets"
secrets_manager_recovery_window_in_days = 7
secrets_manager_values = {
  POSTGRES_DB       = ""
  POSTGRES_USER     = ""
  POSTGRES_PASSWORD = ""
  AUTH_DB_URL       = ""
  PRODUCTS_DB_URL   = ""
  ORDERS_DB_URL     = ""
  USERS_DB_URL      = ""
}
