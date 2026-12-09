# =============================================================================
# secrets-manager — creates one AWS Secrets Manager secret that External Secrets
# Operator (ESO) syncs into the cluster as a K8s Secret (via the ClusterSecretStore
# the addons module installs). The ESO IRSA policy already allows any secret in the
# account/region, so no IAM change is needed for a new secret id.
#
# Workflow: Terraform creates the secret with PLACEHOLDER values now; you fill the
# real values later (console / CLI). The version's lifecycle ignores secret_string,
# so Terraform never overwrites what you set out-of-band.
# =============================================================================

resource "aws_secretsmanager_secret" "this" {
  name                    = var.name
  description             = var.description
  kms_key_id              = var.kms_key_id
  recovery_window_in_days = var.recovery_window_in_days
  tags                    = merge(var.tags, { Name = var.name })
}

resource "aws_secretsmanager_secret_version" "this" {
  secret_id = aws_secretsmanager_secret.this.id

  # Placeholder JSON written once. Empty map -> "{}".
  secret_string = jsonencode(var.secret_values)

  lifecycle {
    # Keep real values you add later (console/CLI) from being reverted on apply.
    ignore_changes = [secret_string]
  }
}
