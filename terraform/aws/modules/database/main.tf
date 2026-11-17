# Which subnets AWS may place the database in. These are the walled-off
# database subnets, which have no route to the internet at all.
resource "aws_db_subnet_group" "this" {
  name       = var.name
  subnet_ids = var.subnet_ids

  tags = merge(var.tags, { Name = var.name })
}

# The firewall around the database. Empty on purpose: a security group with no
# rules refuses everything, and we add back only what is needed.
resource "aws_security_group" "this" {
  name        = "${var.name}-database"
  description = "Who may connect to the ${var.name} database."
  vpc_id      = var.vpc_id

  tags = merge(var.tags, { Name = "${var.name}-database" })
}

# The one way in: PostgreSQL's port, from anything wearing the EKS workers'
# badge. Not an address range, so a machine that merely sits in the same
# subnets is not admitted.
resource "aws_vpc_security_group_ingress_rule" "from_cluster" {
  security_group_id            = aws_security_group.this.id
  referenced_security_group_id = var.allowed_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  description                  = "PostgreSQL from the cluster's workers"
}

# No outbound rule, deliberately. A database answers questions, it never starts
# a conversation. Same reasoning as the database subnets having no route out.

resource "aws_db_instance" "this" {
  identifier     = var.name
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage = var.allocated_storage
  # Let AWS grow the disk rather than fail at 3am when it fills.
  max_allocated_storage = var.allocated_storage * 5

  # Off by default. A database holding wages and hours is encrypted at rest.
  storage_encrypted = true

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.this.id]
  publicly_accessible    = false

  # AWS generates the password, stores it in Secrets Manager and rotates it.
  # Terraform never sees it, so it cannot end up in state. See ADR-0021.
  username                    = "kavira"
  manage_master_user_password = true

  multi_az                = var.multi_az
  backup_retention_period = var.backup_retention_days

  # Times are UTC. 09:00 UTC is about 1am Pacific, which is the quiet hour for
  # US customers. On 2026-09-15 a scheduled snapshot in the lab fired at 8am
  # local and helped cause an outage, so this window is chosen rather than
  # inherited.
  backup_window      = "09:00-10:00"
  maintenance_window = "sun:10:30-sun:11:30"

  # Refuse to be deleted by accident, and take a last backup if ever deleted
  # on purpose.
  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.name}-final"

  tags = merge(var.tags, { Name = var.name })
}