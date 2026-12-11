locals {
  common_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "Terraform"
    Owner       = var.owner
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = local.common_tags
  }
}

# ---------------------------------------------------------------------------
# 1. Networking (foundation — no dependencies)
# ---------------------------------------------------------------------------
module "vpc" {
  source = "../modules/vpc"

  vpc_name        = var.vpc_name
  cidr_block      = var.vpc_cidr
  cluster_name    = var.cluster_name
  public_subnets  = var.public_subnets
  private_subnets = var.private_subnets
  tags            = local.common_tags
}

# ---------------------------------------------------------------------------
# 2. ECR repositories (independent — no dependencies)
# ---------------------------------------------------------------------------
module "ecr" {
  source = "../modules/ecr"

  repositories         = var.repositories
  image_tag_mutability = var.ecr_image_tag_mutability
  force_delete         = var.ecr_force_delete
  tags                 = local.common_tags
}

# ---------------------------------------------------------------------------
# RDS Postgres (optional) — private subnets, reachable only from EKS nodes
# ---------------------------------------------------------------------------
module "rds" {
  source = "../modules/rds"
  count  = var.enable_rds ? 1 : 0

  identifier                 = var.rds_identifier
  db_name                    = var.rds_db_name
  engine_version             = var.rds_engine_version
  instance_class             = var.rds_instance_class
  allocated_storage          = var.rds_allocated_storage
  multi_az                   = var.rds_multi_az
  master_username            = var.rds_master_username
  master_password            = var.rds_master_password
  deletion_protection        = var.rds_deletion_protection
  skip_final_snapshot        = var.rds_skip_final_snapshot
  vpc_id                     = module.vpc.vpc_id
  subnet_ids                 = module.vpc.private_subnet_ids
  allowed_security_group_ids = [module.eks.cluster_security_group_id]
  tags                       = local.common_tags

  depends_on = [module.eks]
}

# ---------------------------------------------------------------------------
# AWS Secrets Manager (optional) — app secret ESO syncs into the cluster.
# Created with placeholder values; fill the real values later (see module).
# ---------------------------------------------------------------------------
module "secrets_manager" {
  source = "../modules/secrets-manager"
  count  = var.enable_secrets_manager ? 1 : 0

  name                    = var.secrets_manager_secret_name
  description             = var.secrets_manager_description
  secret_values           = var.secrets_manager_values
  recovery_window_in_days = var.secrets_manager_recovery_window_in_days
  tags                    = local.common_tags
}

# ---------------------------------------------------------------------------
# 3. DNS + TLS certificate (independent; only created when enable_dns = true)
#    existing Route53 zone; ACM cert + validation records
# ---------------------------------------------------------------------------
module "dns" {
  source = "../modules/dns"
  count  = var.enable_dns ? 1 : 0

  domain           = var.domain
  hosted_zone_name = var.hosted_zone_name
  tags             = local.common_tags
}

# ---------------------------------------------------------------------------
# 4. EKS cluster, nodes, IRSA, managed add-ons (depends on: vpc)
# ---------------------------------------------------------------------------
module "eks" {
  source = "../modules/eks"

  cluster_name        = var.cluster_name
  cluster_version     = var.cluster_version
  node_group_name     = var.node_group_name
  private_subnet_ids  = module.vpc.private_subnet_ids
  public_subnet_ids   = module.vpc.public_subnet_ids
  instance_types      = var.instance_types
  capacity_type       = var.capacity_type
  desired_size        = var.desired_size
  min_size            = var.min_size
  max_size            = var.max_size
  disk_size           = var.disk_size
  node_labels         = var.node_labels
  public_access_cidrs = var.public_access_cidrs
  tags                = local.common_tags

  depends_on = [module.vpc]
}

# ---------------------------------------------------------------------------
# Kubernetes / Helm providers (exec auth so the token can't expire mid-apply)
# These read module.eks outputs, so they are only usable once eks exists.
# ---------------------------------------------------------------------------
provider "kubernetes" {
  alias                  = "eks"
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
  }
}

provider "helm" {
  alias = "eks"

  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
    }
  }
}

# ---------------------------------------------------------------------------
# 5. Platform add-ons: ALB controller, ExternalDNS, metrics-server, gp3 SC
#    (depends on: eks)
# ---------------------------------------------------------------------------
module "addons" {
  source = "../modules/addons"

  providers = {
    kubernetes = kubernetes.eks
    helm       = helm.eks
  }

  cluster_name              = module.eks.cluster_name
  region                    = var.region
  vpc_id                    = module.vpc.vpc_id
  alb_controller_role_arn   = module.eks.alb_controller_role_arn
  external_dns_role_arn     = module.eks.external_dns_role_arn
  domain                    = var.domain
  enable_external_dns       = var.enable_dns
  enable_external_secrets   = var.enable_external_secrets
  external_secrets_role_arn = module.eks.external_secrets_role_arn
  cluster_secret_store_name = var.cluster_secret_store_name
  # metrics-server disabled for now (its chart is on the slow GitHub-asset path and
  # the app doesn't need it). Set true to install `kubectl top` / HPA support.
  enable_metrics_server = false

  # Fluent Bit -> CloudWatch Logs (ships container logs). IRSA role from the eks module.
  enable_fluent_bit   = var.enable_fluent_bit
  fluent_bit_role_arn = module.eks.fluent_bit_irsa_role_arn

  depends_on = [module.eks]
}

# ---------------------------------------------------------------------------
# 6. ArgoCD (GitOps), exposed via ALB Ingress / LoadBalancer
#    (depends on: addons)
# ---------------------------------------------------------------------------
# NOTE: ArgoCD is temporarily disabled (deferred — manual Helm deploy first; also
# Enabled 2026-12-11 for GitOps auto-deploy. The config repo is PRIVATE, so supply
# a read token out-of-band: export TF_VAR_argocd_repo_password='<github PAT>'.
module "argocd" {
  source = "../modules/argocd"

  providers = {
    kubernetes = kubernetes.eks
    helm       = helm.eks
  }

  domain             = var.domain
  expose_via_ingress = var.expose_admin_uis
  enable_tls         = var.enable_dns

  # Private config-repo credential (token via TF_VAR_argocd_repo_password).
  repo_url      = var.argocd_repo_url
  repo_username = var.argocd_repo_username
  repo_password = var.argocd_repo_password

  depends_on = [module.addons]
}

# ---------------------------------------------------------------------------
# 7. Monitoring: kube-prometheus-stack (Prometheus + Grafana + Alertmanager)
#    (depends on: addons)
# ---------------------------------------------------------------------------
# Monitoring: kube-prometheus-stack (Prometheus + Grafana + Alertmanager).
# Enabled 2026-12-11. Supply the Grafana admin password out-of-band:
#   export TF_VAR_grafana_admin_password='choose-a-strong-password'
module "monitoring" {
  source = "../modules/monitoring"

  providers = {
    kubernetes = kubernetes.eks
    helm       = helm.eks
  }

  domain                 = var.domain
  expose_via_ingress     = var.expose_admin_uis
  enable_tls             = var.enable_dns
  grafana_admin_password = var.grafana_admin_password

  depends_on = [module.addons]
}
