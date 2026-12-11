# =============================================================================
# rds — managed Postgres for an app, placed in the cluster's PRIVATE subnets and
# reachable ONLY from the EKS nodes. Mirrors the manual CLI steps in
# deploy-helm.md §5, but versioned like the rest of the stack.
#
# The master password is NOT generated here; pass it via TF_VAR_rds_master_password
# and reuse the same value in the app's AWS Secrets Manager DSN (POSTGRES_URL).
# =============================================================================

# Which private subnets RDS may place the instance in.
resource "aws_db_subnet_group" "this" {
  name        = "${var.identifier}-subnets"
  description = "${var.identifier} - private subnets"
  subnet_ids  = var.subnet_ids
  tags        = merge(var.tags, { Name = "${var.identifier}-subnets" })
}

# Dedicated SG: the only inbound rule is the DB port from the EKS nodes.
resource "aws_security_group" "this" {
  name        = "${var.identifier}-rds-sg"
  description = "${var.identifier} - allow ${var.port} from EKS nodes only"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.identifier}-rds-sg" })
}

# count (not for_each) because the SG ids come from the EKS module and are only
# known at apply time; for_each keys must be known at plan time, count only needs
# the list length (known).
resource "aws_vpc_security_group_ingress_rule" "db_from_cluster" {
  count = length(var.allowed_security_group_ids)

  security_group_id            = aws_security_group.this.id
  description                  = "Postgres from EKS cluster security group"
  from_port                    = var.port
  to_port                      = var.port
  ip_protocol                  = "tcp"
  referenced_security_group_id = var.allowed_security_group_ids[count.index]
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.this.id
  description       = "Allow all egress"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_db_instance" "this" {
  identifier     = var.identifier
  engine         = var.engine
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage > 0 ? var.max_allocated_storage : null
  storage_type          = "gp3"
  storage_encrypted     = var.storage_encrypted

  db_name  = var.db_name
  username = var.master_username
  password = var.master_password
  port     = var.port

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.this.id]
  publicly_accessible    = var.publicly_accessible
  multi_az               = var.multi_az

  backup_retention_period   = var.backup_retention_period
  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${var.identifier}-final"
  apply_immediately         = var.apply_immediately

  tags = merge(var.tags, { Name = var.identifier })
}
