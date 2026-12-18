output "account_id" {
  description = "Compte AWS sur lequel le plan a tourné."
  value       = data.aws_caller_identity.current.account_id
}

output "caller_arn" {
  description = "Identité utilisée (doit finir par user/<nom>, jamais root)."
  value       = data.aws_caller_identity.current.arn
}

output "availability_zones" {
  description = "Zones disponibles dans la région ; P3 en utilisera deux."
  value       = slice(data.aws_availability_zones.available.names, 0, 2)
}

output "name_prefix" {
  description = "Préfixe des ressources P3."
  value       = local.name_prefix
}

output "vpc_id" {
  description = "VPC de P3."
  value       = aws_vpc.main.id
}

output "bucket_main" {
  description = "Bucket S3 principal (S3_BUCKET)."
  value       = aws_s3_bucket.this["main"].id
}

output "bucket_archive" {
  description = "Bucket S3 d'archive (S3_ARCHIVE_BUCKET)."
  value       = aws_s3_bucket.this["archive"].id
}

output "app_url" {
  description = "URL de la plateforme (nom DNS de l'ALB), à passer à `make smoke URL=...`."
  value       = "http://${aws_lb.main.dns_name}"
}

output "ecs_cluster" {
  description = "Cluster ECS."
  value       = aws_ecs_cluster.main.name
}

output "rds_endpoint" {
  description = "Adresse de la base RDS."
  value       = aws_db_instance.main.address
}

output "alarms_topic_arn" {
  description = "Topic SNS des alarmes."
  value       = aws_sns_topic.alarms.arn
}
