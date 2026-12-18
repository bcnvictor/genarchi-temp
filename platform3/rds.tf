# RDS PostgreSQL : une instance au quotidien, standby Multi-AZ pour la démo (var.rds_multi_az).

resource "aws_db_subnet_group" "main" {
  name       = "${local.name_prefix}-db"
  subnet_ids = [for s in aws_subnet.private : s.id]

  tags = { Name = "${local.name_prefix}-db" }
}

resource "aws_db_instance" "main" {
  identifier = "${local.name_prefix}-db"

  engine         = "postgres"
  engine_version = "16"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "minimoodle"
  username = "minimoodle"
  password = random_password.db.result

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  multi_az               = var.rds_multi_az

  # Sauvegardes automatiques et restauration à un instant donné.
  backup_retention_period = 1
  copy_tags_to_snapshot   = true

  # Plateforme jetable : un destroy ne doit pas rester bloqué.
  skip_final_snapshot = true
  deletion_protection = false

  # Les changements de Multi-AZ doivent s'appliquer tout de suite pour la démo.
  apply_immediately = true
}
