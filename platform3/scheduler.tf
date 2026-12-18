# Planification : EventBridge Scheduler lance close-due et archive-closed comme tâches ECS ponctuelles.
# Équivalent du cron d'une VM en P2, sans serveur à maintenir.

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name_prefix}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

resource "aws_iam_role_policy" "scheduler" {
  name = "run-job"
  role = aws_iam_role.scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ecs:RunTask"]
        Resource = ["${aws_ecs_task_definition.job.arn_without_revision}:*"]
        Condition = {
          ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn }
        }
      },
      {
        Effect   = "Allow"
        Action   = ["iam:PassRole"]
        Resource = [aws_iam_role.execution.arn, aws_iam_role.task.arn]
      },
    ]
  })
}

locals {
  jobs = {
    close-due      = { expression = "rate(5 minutes)", command = ["close-due"] }
    archive-closed = { expression = "rate(1 hour)", command = ["archive-closed"] }
  }
}

resource "aws_scheduler_schedule" "job" {
  for_each = local.jobs

  name                = "${local.name_prefix}-${each.key}"
  schedule_expression = each.value.expression

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.scheduler.arn

    ecs_parameters {
      task_definition_arn = aws_ecs_task_definition.job.arn
      launch_type         = "FARGATE"
      task_count          = 1

      network_configuration {
        subnets          = [for s in aws_subnet.public : s.id]
        security_groups  = [aws_security_group.tasks.id]
        assign_public_ip = true
      }
    }

    # Surcharge la commande du conteneur : `minimoodle <commande>`.
    input = jsonencode({
      containerOverrides = [{ name = "job", command = each.value.command }]
    })
  }
}
