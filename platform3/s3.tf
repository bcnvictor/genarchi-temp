# Deux buckets S3 : le principal (rendus en cours, exports) et l'archive.
# Accès par le rôle IAM des tâches (défini avec ECS), aucune clé d'accès.

locals {
  buckets = {
    main    = "${local.name_prefix}-main-${data.aws_caller_identity.current.account_id}"
    archive = "${local.name_prefix}-archive-${data.aws_caller_identity.current.account_id}"
  }
}

resource "aws_s3_bucket" "this" {
  for_each = local.buckets

  bucket = each.value

  # Plateforme jetable : `terraform destroy` doit pouvoir vider les buckets versionnés.
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each = aws_s3_bucket.this

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Sauvegarde côté P3 : le versioning protège contre l'écrasement et la suppression.
resource "aws_s3_bucket_versioning" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Nettoyage des anciennes versions et des envois incomplets, pour limiter le coût.
# L'archive passe en plus en classe moins chère, mais à accès immédiat : l'appli
# télécharge directement les rendus archivés (donc pas de Glacier).
resource "aws_s3_bucket_lifecycle_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    id     = "nettoyage"
    status = "Enabled"

    filter {}

    dynamic "transition" {
      for_each = each.key == "archive" ? [1] : []
      content {
        days          = 30
        storage_class = "STANDARD_IA"
      }
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.this]
}
