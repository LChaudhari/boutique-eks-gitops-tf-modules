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

locals {
  # HTTPS Ingress path: only when we're exposing publicly AND have TLS (a domain).
  admin_ingress_enabled = var.expose_via_ingress && var.enable_tls
  # Domainless public path: expose over a plain-HTTP LoadBalancer service instead.
  # Otherwise stay ClusterIP (reachable via port-forward only).
  admin_service_type = (var.expose_via_ingress && !var.enable_tls) ? "LoadBalancer" : "ClusterIP"

  # Internet-facing NLB annotations for the domainless LoadBalancer service.
  # The AWS LB Controller defaults type=LoadBalancer NLBs to INTERNAL (private,
  # unreachable from a browser), so we must set the scheme explicitly. Rendered
  # ONLY when admin_service_type == "LoadBalancer"; empty ({}) in domain mode
  # where the service is ClusterIP behind an ALB Ingress.
  admin_lb_annotations = local.admin_service_type == "LoadBalancer" ? {
    "service.beta.kubernetes.io/aws-load-balancer-type"   = "external"
    "service.beta.kubernetes.io/aws-load-balancer-scheme" = "internet-facing"
    # Optionally lock this public admin UI to your IP (plain HTTP, no TLS):
    # "service.beta.kubernetes.io/aws-load-balancer-source-ranges" = "<your.ip>/32"
  } : {}

  # Shared ALB Ingress annotations. The Load Balancer Controller auto-discovers
  # the ACM cert by matching the Ingress host against the wildcard SAN, so no
  # certificate-arn is hard-coded here.
  alb_annotations = {
    "alb.ingress.kubernetes.io/scheme"           = "internet-facing"
    "alb.ingress.kubernetes.io/target-type"      = "ip"
    "alb.ingress.kubernetes.io/listen-ports"     = "[{\"HTTP\":80},{\"HTTPS\":443}]"
    "alb.ingress.kubernetes.io/ssl-redirect"     = "443"
    "alb.ingress.kubernetes.io/healthcheck-path" = "/"
  }
}

resource "kubernetes_namespace_v1" "argocd" {
  metadata {
    name = "argocd"
  }
}

# ---------------------------------------------------------------------------
# ArgoCD. Public traffic is HTTPS via the ALB (ACM); server.insecure only
# applies to the internal ALB -> argocd-server hop inside the VPC.
# ---------------------------------------------------------------------------
resource "helm_release" "argocd" {
  name      = "argocd"
  namespace = kubernetes_namespace_v1.argocd.metadata[0].name
  # Vendored locally (charts/argo-cd) instead of pulling from argoproj.github.io:
  # the chart .tgz is served off GitHub's release-asset CDN, whose body-GET times
  # out on this network (same issue ESO hit). Installing from the on-disk path
  # avoids any download. version is pinned by the vendored Chart.yaml
  # (var.argocd_chart_version). To update: re-pull that version into charts/.
  chart = "${path.module}/charts/argo-cd"

  create_namespace = false

  values = [
    yamlencode({
      configs = {
        params = {
          "server.insecure" = true
        }
      }
      server = {
        service = {
          type        = local.admin_service_type
          annotations = local.admin_lb_annotations
        }
        ingress = {
          enabled          = local.admin_ingress_enabled
          ingressClassName = "alb"
          hostname         = "argocd.${var.domain}"
          path             = "/"
          pathType         = "Prefix"
          annotations      = local.alb_annotations
          tls              = false
        }
      }
    })
  ]
}

# ---------------------------------------------------------------------------
# Repository credential for the PRIVATE config repo. ArgoCD discovers any Secret
# in its namespace labelled argocd.argoproj.io/secret-type: repository and uses
# it for both the ApplicationSet git generator and the Application sources that
# point at this repo URL. Created only when a token is supplied.
# ---------------------------------------------------------------------------
resource "kubernetes_secret_v1" "config_repo" {
  count = var.repo_password != "" ? 1 : 0

  metadata {
    name      = "boutique-config-repo"
    namespace = kubernetes_namespace_v1.argocd.metadata[0].name
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }

  data = {
    type     = "git"
    url      = var.repo_url
    username = var.repo_username
    password = var.repo_password
  }

  depends_on = [helm_release.argocd]
}
