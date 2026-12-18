# Secrets de P3 : générés par Terraform, un jeu par plateforme, jamais écrits dans le repo.
# Les valeurs vivent dans le state (chiffré) et dans SSM Parameter Store, d'où ECS les injecte.
# DATABASE_URL, AMQP_URL et SMTP_PASSWORD seront ajoutés avec RDS, Amazon MQ et SES,
# car ils dépendent de leurs points d'accès.

resource "random_password" "jwt_secret" {
  length  = 64
  special = false # >= 32 caractères exigés par l'appli
}

# Sans caractère spécial : ces mots de passe finissent dans des URL (DATABASE_URL, AMQP_URL).
resource "random_password" "db" {
  length  = 32
  special = false
}

resource "random_password" "mq" {
  length  = 32
  special = false
}

resource "aws_ssm_parameter" "jwt_secret" {
  name        = "/${local.name_prefix}/JWT_SECRET"
  description = "Cle HS256 des JWT, identique pour toutes les taches web"
  type        = "SecureString"
  value       = random_password.jwt_secret.result
}

# --- Secrets qui dépendent des points d'accès (RDS, MQ, SES) ---

resource "aws_ssm_parameter" "database_url" {
  name        = "/${local.name_prefix}/DATABASE_URL"
  description = "Connexion PostgreSQL (TLS obligatoire)"
  type        = "SecureString"
  value       = "postgresql://${aws_db_instance.main.username}:${random_password.db.result}@${aws_db_instance.main.address}:${aws_db_instance.main.port}/${aws_db_instance.main.db_name}?sslmode=require"
}

resource "aws_ssm_parameter" "amqp_url" {
  name        = "/${local.name_prefix}/AMQP_URL"
  description = "Connexion Amazon MQ (amqps)"
  type        = "SecureString"
  value       = local.amqp_url
}

resource "aws_ssm_parameter" "smtp_password" {
  name        = "/${local.name_prefix}/SMTP_PASSWORD"
  description = "Mot de passe SMTP SES, derive de la cle IAM"
  type        = "SecureString"
  value       = aws_iam_access_key.smtp.ses_smtp_password_v4
}
