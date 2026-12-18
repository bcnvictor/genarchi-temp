# Entrée HTTP : Application Load Balancer sur les deux zones (D5 : HTTP seul en phase 1).

resource "aws_lb" "main" {
  name               = "${local.name_prefix}-alb"
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = [for s in aws_subnet.public : s.id]
}

resource "aws_lb_target_group" "web" {
  name        = "${local.name_prefix}-web"
  vpc_id      = aws_vpc.main.id
  port        = 8000
  protocol    = "HTTP"
  target_type = "ip" # Fargate

  # Laisse aux requêtes en cours le temps de finir (SIGTERM : 30 s côté appli).
  deregistration_delay = 30

  # /api/health ne teste pas les dépendances : une panne de base ne vide pas le service.
  health_check {
    path                = "/api/health"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.web.arn
  }
}
