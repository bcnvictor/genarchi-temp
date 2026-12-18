# Amazon MQ for RabbitMQ 4, cluster de 3 brokers (D1). Allumé seulement pendant les sessions de test :
# var.mq_enabled = false le détruit sans toucher au reste.

resource "aws_mq_broker" "main" {
  count = var.mq_enabled ? 1 : 0

  broker_name         = "${local.name_prefix}-mq"
  engine_type         = "RabbitMQ"
  engine_version      = "4.2"
  host_instance_type  = "mq.m7g.medium"
  deployment_mode     = "CLUSTER_MULTI_AZ"
  publicly_accessible = false
  security_groups     = [aws_security_group.mq.id]

  # Un cluster RabbitMQ n'accepte qu'un seul subnet : Amazon MQ répartit lui-même
  # les 3 brokers sur les zones de la région (point à vérifier au premier apply).
  subnet_ids = [aws_subnet.private[local.azs[0]].id]

  auto_minor_version_upgrade = true
  apply_immediately          = true

  user {
    username = "minimoodle"
    password = random_password.mq.result
  }
}

locals {
  # Même schéma d'URL dans les deux cas ; sans broker, un nom qui ne résout pas.
  mq_endpoint = var.mq_enabled ? aws_mq_broker.main[0].instances[0].endpoints[0] : "amqps://broker-absent.invalid:5671"
  amqp_url    = replace(local.mq_endpoint, "amqps://", "amqps://minimoodle:${random_password.mq.result}@")
}
