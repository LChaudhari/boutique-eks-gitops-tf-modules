variable "domain" {
  description = "Apex domain; ArgoCD is exposed at argocd.<domain> when TLS is enabled"
  type        = string
}

variable "expose_via_ingress" {
  description = "Expose ArgoCD publicly (HTTPS Ingress when enable_tls, else a public HTTP LoadBalancer service). When false, it stays ClusterIP (port-forward)."
  type        = bool
  default     = true
}

variable "enable_tls" {
  description = "Serve ArgoCD over HTTPS via ALB Ingress + ACM (requires a domain). When false, expose it domainless over plain HTTP via a LoadBalancer service."
  type        = bool
  default     = true
}

variable "argocd_chart_version" {
  description = "Helm chart version for argo-cd"
  type        = string
  default     = "6.7.0"
}

# --- Private config-repo credential -----------------------------------------
# When repo_password is set, create a repository Secret so ArgoCD (the git
# generator + the Application sources) can read the PRIVATE config repo.
variable "repo_url" {
  description = "HTTPS URL of the private config repo ArgoCD reads (must match the appset repoURL). Empty = no credential (public repo)."
  type        = string
  default     = ""
}

variable "repo_username" {
  description = "Username for the repo credential. For a GitHub PAT any non-empty value works (e.g. the GitHub username)."
  type        = string
  default     = "git"
}

variable "repo_password" {
  description = "Read token/PAT for the private config repo. Supply via TF_VAR_argocd_repo_password; empty = no credential created."
  type        = string
  sensitive   = true
  default     = ""
}
