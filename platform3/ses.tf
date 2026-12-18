# SES en sandbox, par son interface SMTP (D3). Un utilisateur IAM dédié, limité à l'envoi.
# C'est la seule clé d'accès de P3 ; elle vit dans le state chiffré.

resource "aws_ses_email_identity" "verified" {
  for_each = toset(var.ses_verified_emails)

  email = each.value
}

resource "aws_iam_user" "smtp" {
  name = "${local.name_prefix}-smtp"
}

resource "aws_iam_user_policy" "smtp" {
  name = "send-email"
  user = aws_iam_user.smtp.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ses:SendRawEmail"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_access_key" "smtp" {
  user = aws_iam_user.smtp.name
}

locals {
  smtp_host = "email-smtp.${var.region}.amazonaws.com"
}
