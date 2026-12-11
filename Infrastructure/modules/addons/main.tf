terraform {
  required_providers {
    kubernetes = {
      source = "hashicorp/kubernetes"
    }
    helm = {
      source = "hashicorp/helm"
    }
  }
}

# ---------------------------------------------------------------------------
# AWS Load Balancer Controller — provisions ALBs from Ingress objects.
# ---------------------------------------------------------------------------
resource "helm_release" "aws_load_balancer_controller" {
  name       = "aws-load-balancer-controller"
  namespace  = "kube-system"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = var.alb_controller_chart_version

  values = [
    yamlencode({
      clusterName = var.cluster_name
      region      = var.region
      vpcId       = var.vpc_id

      serviceAccount = {
        create = true
        name   = "aws-load-balancer-controller"
        annotations = {
          "eks.amazonaws.com/role-arn" = var.alb_controller_role_arn
        }
      }
    })
  ]
}

# ---------------------------------------------------------------------------
# ExternalDNS — keeps Route53 records in sync with Ingress hosts.
# ---------------------------------------------------------------------------
resource "helm_release" "external_dns" {
  count = var.enable_external_dns ? 1 : 0

  name       = "external-dns"
  namespace  = "kube-system"
  repository = "https://kubernetes-sigs.github.io/external-dns/"
  chart      = "external-dns"
  version    = var.external_dns_chart_version

  values = [
    yamlencode({
      provider      = "aws"
      policy        = "upsert-only"
      registry      = "txt"
      txtOwnerId    = var.cluster_name
      domainFilters = [var.domain]
      sources       = ["service", "ingress"]

      serviceAccount = {
        create = true
        name   = "external-dns"
        annotations = {
          "eks.amazonaws.com/role-arn" = var.external_dns_role_arn
        }
      }
    })
  ]
}

# ---------------------------------------------------------------------------
# External Secrets Operator — syncs AWS Secrets Manager into K8s Secrets.
# ---------------------------------------------------------------------------
resource "helm_release" "external_secrets" {
  count = var.enable_external_secrets ? 1 : 0

  name             = "external-secrets"
  namespace        = var.external_secrets_namespace
  create_namespace = true
  # Vendored locally (charts/external-secrets) instead of pulling from
  # charts.external-secrets.io: the chart .tgz is served off GitHub's release-asset
  # CDN, whose body-GET times out on this network. Installing from the on-disk path
  # avoids any download. To update: re-pull that version into charts/ and bump here.
  chart = "${path.module}/charts/external-secrets"

  values = [
    yamlencode({
      installCRDs = true

      serviceAccount = {
        create = true
        name   = var.external_secrets_service_account
        annotations = {
          "eks.amazonaws.com/role-arn" = var.external_secrets_role_arn
        }
      }
    })
  ]
}

# ClusterSecretStore pointed at AWS Secrets Manager. Applied as a local Helm
# chart so it lands after the ESO CRDs exist (a kubernetes_manifest would need
# the CRD present at plan-time and fail on a fresh cluster).
resource "helm_release" "cluster_secret_store" {
  count = var.enable_external_secrets ? 1 : 0

  name      = "cluster-secret-store"
  namespace = var.external_secrets_namespace
  chart     = "${path.module}/charts/cluster-secret-store"

  set = [
    {
      name  = "name"
      value = var.cluster_secret_store_name
    },
    {
      name  = "region"
      value = var.region
    },
    {
      name  = "serviceAccount.name"
      value = var.external_secrets_service_account
    },
    {
      name  = "serviceAccount.namespace"
      value = var.external_secrets_namespace
    },
  ]

  depends_on = [helm_release.external_secrets]
}

# ---------------------------------------------------------------------------
# metrics-server — powers `kubectl top` and the Horizontal Pod Autoscaler.
# ---------------------------------------------------------------------------
resource "helm_release" "metrics_server" {
  count = var.enable_metrics_server ? 1 : 0

  name       = "metrics-server"
  namespace  = "kube-system"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = var.metrics_server_chart_version
}

# ---------------------------------------------------------------------------
# Fluent Bit -> CloudWatch Logs (aws-for-fluent-bit DaemonSet).
# Reads /var/log/containers/* on each node and ships to CloudWatch. The SA name
# and namespace are fixed (amazon-cloudwatch/aws-for-fluent-bit) to satisfy the
# fluent_bit IRSA trust policy in the eks module.
# ---------------------------------------------------------------------------
resource "helm_release" "aws_for_fluent_bit" {
  count = var.enable_fluent_bit ? 1 : 0

  name             = "aws-for-fluent-bit"
  namespace        = var.fluent_bit_namespace
  create_namespace = true
  repository       = "https://aws.github.io/eks-charts"
  chart            = "aws-for-fluent-bit"
  version          = var.fluent_bit_chart_version

  values = [
    yamlencode({
      serviceAccount = {
        create = true
        name   = "aws-for-fluent-bit"
        annotations = {
          "eks.amazonaws.com/role-arn" = var.fluent_bit_role_arn
        }
      }

      # Ship to CloudWatch Logs; disable the chart's other outputs.
      cloudWatchLogs = {
        enabled          = true
        region           = var.region
        logGroupName     = coalesce(var.fluent_bit_log_group_name, "/aws/eks/${var.cluster_name}/application")
        autoCreateGroup  = true
        logRetentionDays = var.fluent_bit_log_retention_days
        logStreamPrefix  = "${var.cluster_name}-"
      }
      firehose      = { enabled = false }
      kinesis       = { enabled = false }
      elasticsearch = { enabled = false }
    })
  ]
}

# ---------------------------------------------------------------------------
# Encrypted gp3 StorageClass for Prometheus/Grafana/Postgres PVCs.
# Not marked default to avoid clashing with the EKS-provided gp2 default.
# ---------------------------------------------------------------------------
resource "kubernetes_storage_class_v1" "gp3" {
  count = var.create_gp3_storage_class ? 1 : 0

  metadata {
    name = "gp3"
  }

  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  parameters = {
    type      = "gp3"
    encrypted = "true"
  }
}
