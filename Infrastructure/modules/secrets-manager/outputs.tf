output "secret_arn" {
  description = "ARN of the Secrets Manager secret"
  value       = aws_secretsmanager_secret.this.arn
}

output "secret_name" {
  description = "Name / id of the secret (reference this as externalSecret.dataFrom.extract.key in the app values)"
  value       = aws_secretsmanager_secret.this.name
}
