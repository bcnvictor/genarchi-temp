# Réseau de P3 : un VPC sur deux zones, un subnet public et un subnet privé par zone.
# Pas de NAT Gateway (budget) : les tâches Fargate sont en subnet public avec une IP publique.

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)

  # 10.30.0.0/16 découpé en /24 : publics en 10.30.0.x et 10.30.1.x, privés en 10.30.10.x et 10.30.11.x.
  public_subnets  = { for i, az in local.azs : az => cidrsubnet(var.vpc_cidr, 8, i) }
  private_subnets = { for i, az in local.azs : az => cidrsubnet(var.vpc_cidr, 8, i + 10) }
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${local.name_prefix}-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-igw" }
}

# --- Subnets publics : ALB et tâches Fargate (IP publique attribuée par ECS) ---

resource "aws_subnet" "public" {
  for_each = local.public_subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value

  tags = { Name = "${local.name_prefix}-public-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-public" }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# --- Subnets privés : RDS et Amazon MQ. Aucune route vers Internet. ---

resource "aws_subnet" "private" {
  for_each = local.private_subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value

  tags = { Name = "${local.name_prefix}-private-${each.key}" }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-private" }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

# Endpoint S3 de type gateway (gratuit) : le trafic S3 reste sur le réseau AWS.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.public.id, aws_route_table.private.id]

  tags = { Name = "${local.name_prefix}-s3" }
}

# --- Security groups, en chaîne : Internet -> ALB -> tâches -> RDS et MQ ---
# Les règles sont des ressources séparées pour éviter les dépendances circulaires.

resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb"
  description = "Application Load Balancer : HTTP depuis Internet"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-alb" }
}

resource "aws_security_group" "tasks" {
  name        = "${local.name_prefix}-tasks"
  description = "Taches ECS (web, worker, jobs) : trafic entrant depuis ALB seulement"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-tasks" }
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds"
  description = "RDS PostgreSQL : depuis les taches seulement"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-rds" }
}

resource "aws_security_group" "mq" {
  name        = "${local.name_prefix}-mq"
  description = "Amazon MQ RabbitMQ : AMQPS depuis les taches seulement"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-mq" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP depuis Internet"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "alb_to_tasks" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Vers les taches web"
  referenced_security_group_id = aws_security_group.tasks.id
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
}

resource "aws_vpc_security_group_ingress_rule" "tasks_from_alb" {
  security_group_id            = aws_security_group.tasks.id
  description                  = "Web (port 8000) depuis ALB"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
}

# Les tâches sortent librement : ghcr.io, API AWS, SES, RDS, MQ.
resource "aws_vpc_security_group_egress_rule" "tasks_all" {
  security_group_id = aws_security_group.tasks.id
  description       = "Sortie libre (ghcr.io, API AWS, RDS, MQ, SES)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_tasks" {
  security_group_id            = aws_security_group.rds.id
  description                  = "PostgreSQL depuis les taches"
  referenced_security_group_id = aws_security_group.tasks.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_ingress_rule" "mq_from_tasks" {
  security_group_id            = aws_security_group.mq.id
  description                  = "AMQPS depuis les taches"
  referenced_security_group_id = aws_security_group.tasks.id
  ip_protocol                  = "tcp"
  from_port                    = 5671
  to_port                      = 5671
}

# Les brokers d'un cluster Amazon MQ doivent pouvoir se parler entre eux.
resource "aws_vpc_security_group_ingress_rule" "mq_self" {
  security_group_id            = aws_security_group.mq.id
  description                  = "Trafic inter-brokers du cluster"
  referenced_security_group_id = aws_security_group.mq.id
  ip_protocol                  = "-1"
}

resource "aws_vpc_security_group_egress_rule" "mq_self" {
  security_group_id            = aws_security_group.mq.id
  description                  = "Trafic inter-brokers du cluster"
  referenced_security_group_id = aws_security_group.mq.id
  ip_protocol                  = "-1"
}
