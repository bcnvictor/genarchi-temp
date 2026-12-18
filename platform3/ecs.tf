# Calcul : cluster ECS Fargate, tâches web et worker, tâche ponctuelle pour la planification.
# Tâches en ARM64 (Graviton, moins cher ; l'image est multi-arch) dans les subnets publics.

resource "aws_ecs_cluster" "main" {
  name = "${local.name_prefix}-cluster"
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/${local.name_prefix}/app"
  retention_in_days = 7
}

locals {
  # Configuration commune à tous les process : seule elle change entre P2 et P3.
  app_environment = [
    { name = "S3_BUCKET", value = aws_s3_bucket.this["main"].id },
    { name = "S3_ARCHIVE_BUCKET", value = aws_s3_bucket.this["archive"].id },
    { name = "S3_REGION", value = var.region },
    { name = "SMTP_HOST", value = local.smtp_host },
    { name = "SMTP_PORT", value = "587" },
    { name = "SMTP_STARTTLS", value = "true" },
    { name = "SMTP_USERNAME", value = aws_iam_access_key.smtp.id },
    { name = "MAIL_FROM", value = var.mail_from },
    { name = "PUBLIC_BASE_URL", value = "http://${aws_lb.main.dns_name}" },
    # Les tâches ne reçoivent que du trafic de l'ALB (security group) : on fait confiance à ses en-têtes.
    { name = "FORWARDED_ALLOW_IPS", value = "*" },
    { name = "TMP_DIR", value = "/tmp" },
  ]

  app_secrets = [
    { name = "DATABASE_URL", valueFrom = aws_ssm_parameter.database_url.arn },
    { name = "AMQP_URL", valueFrom = aws_ssm_parameter.amqp_url.arn },
    { name = "JWT_SECRET", valueFrom = aws_ssm_parameter.jwt_secret.arn },
    { name = "SMTP_PASSWORD", valueFrom = aws_ssm_parameter.smtp_password.arn },
  ]

  # Racine en lecture seule (contrat) ; /tmp est un volume éphémère de la tâche.
  tmp_mount = [{ sourceVolume = "tmp", containerPath = "/tmp", readOnly = false }]
}

# Fabrique la définition d'un conteneur applicatif.
# `stream_prefix` sépare les logs par process dans CloudWatch.
locals {
  container_base = {
    image                  = var.app_image
    readonlyRootFilesystem = true
    environment            = local.app_environment
    secrets                = local.app_secrets
    mountPoints            = local.tmp_mount
    stopTimeout            = 30
  }

  # Le volume /tmp d'une tâche Fargate appartient à root : un conteneur d'init (root, un seul
  # `chmod`) l'ouvre à l'utilisateur 10001 de l'appli. La racine reste en lecture seule.
  init_tmp = merge(local.container_base, {
    name             = "init-tmp"
    user             = "0"
    entryPoint       = ["chmod"]
    command          = ["1777", "/tmp"]
    essential        = false
    environment      = []
    secrets          = []
    logConfiguration = local.log_config["init-tmp"]
  })

  log_config = { for name in ["init-tmp", "migrate", "web", "worker", "job"] : name => {
    logDriver = "awslogs"
    options = {
      "awslogs-group"         = aws_cloudwatch_log_group.app.name
      "awslogs-region"        = var.region
      "awslogs-stream-prefix" = name
    }
  } }
}

# --- web : API et front. `migrate` tourne d'abord, `web` ne démarre que s'il réussit (D4). ---

resource "aws_ecs_task_definition" "web" {
  family                   = "${local.name_prefix}-web"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }

  volume {
    name = "tmp"
  }

  container_definitions = jsonencode([
    local.init_tmp,
    merge(local.container_base, {
      name             = "migrate"
      command          = ["migrate"]
      essential        = false
      logConfiguration = local.log_config["migrate"]
    }),
    merge(local.container_base, {
      name      = "web"
      command   = ["web"]
      essential = true
      portMappings = [
        { containerPort = 8000, protocol = "tcp" },
      ]
      dependsOn = [
        { containerName = "migrate", condition = "SUCCESS" },
        { containerName = "init-tmp", condition = "SUCCESS" },
      ]
      logConfiguration = local.log_config["web"]
    }),
  ])
}

resource "aws_ecs_service" "web" {
  name            = "${local.name_prefix}-web"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.web.arn
  desired_count   = var.web_desired_count
  launch_type     = "FARGATE"

  # Démarrage de migrate + web, avant que l'ALB ne juge la tâche.
  health_check_grace_period_seconds = 60

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = [for s in aws_subnet.public : s.id]
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.web.arn
    container_name   = "web"
    container_port   = 8000
  }

  # L'autoscaling pilote le nombre de tâches.
  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [aws_lb_listener.http]
}

# --- worker : consomme la file, envoie les mails. Pas d'API HTTP, donc pas de healthcheck. ---

resource "aws_ecs_task_definition" "worker" {
  family                   = "${local.name_prefix}-worker"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }

  volume {
    name = "tmp"
  }

  container_definitions = jsonencode([
    local.init_tmp,
    merge(local.container_base, {
      name             = "worker"
      command          = ["worker"]
      essential        = true
      dependsOn        = [{ containerName = "init-tmp", condition = "SUCCESS" }]
      logConfiguration = local.log_config["worker"]
    }),
  ])
}

resource "aws_ecs_service" "worker" {
  name            = "${local.name_prefix}-worker"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = var.worker_desired_count
  launch_type     = "FARGATE"

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = [for s in aws_subnet.public : s.id]
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = true
  }
}

# --- job : tâche ponctuelle lancée par EventBridge Scheduler (la commande est passée à chaque lancement). ---

resource "aws_ecs_task_definition" "job" {
  family                   = "${local.name_prefix}-job"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }

  volume {
    name = "tmp"
  }

  container_definitions = jsonencode([
    local.init_tmp,
    merge(local.container_base, {
      name             = "job"
      command          = ["check-config"]
      essential        = true
      dependsOn        = [{ containerName = "init-tmp", condition = "SUCCESS" }]
      logConfiguration = local.log_config["job"]
    }),
  ])
}

# --- Autoscaling du service web : de var.web_desired_count à var.web_max_count tâches. ---
# Métrique : CPU moyen (point encore ouvert : requêtes par cible).

resource "aws_appautoscaling_target" "web" {
  service_namespace  = "ecs"
  scalable_dimension = "ecs:service:DesiredCount"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.web.name}"
  min_capacity       = var.web_desired_count
  max_capacity       = var.web_max_count
}

resource "aws_appautoscaling_policy" "web_cpu" {
  name               = "${local.name_prefix}-web-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.web.service_namespace
  scalable_dimension = aws_appautoscaling_target.web.scalable_dimension
  resource_id        = aws_appautoscaling_target.web.resource_id

  target_tracking_scaling_policy_configuration {
    target_value       = 60
    scale_out_cooldown = 60
    scale_in_cooldown  = 120

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}
