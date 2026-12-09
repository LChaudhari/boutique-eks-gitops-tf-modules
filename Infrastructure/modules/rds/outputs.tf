output "db_endpoint" {
  description = "RDS endpoint hostname (use in POSTGRES_URL)"
  value       = aws_db_instance.this.address
}

output "db_port" {
  description = "RDS port"
  value       = aws_db_instance.this.port
}

output "db_name" {
  description = "Initial database name"
  value       = aws_db_instance.this.db_name
}

output "db_instance_identifier" {
  description = "RDS instance identifier"
  value       = aws_db_instance.this.identifier
}

output "db_security_group_id" {
  description = "Security group guarding the database"
  value       = aws_security_group.this.id
}

output "db_connection_string_template" {
  description = "DSN template to store in AWS Secrets Manager (fill in the password)"
  value       = "postgres://${var.master_username}:<password>@${aws_db_instance.this.address}:${aws_db_instance.this.port}/${aws_db_instance.this.db_name}?sslmode=require"
}
