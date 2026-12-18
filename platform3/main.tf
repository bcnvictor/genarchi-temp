locals {
  # Préfixe de toutes les ressources P3 (convention commune).
  name_prefix = "gen-archi-p3"
}

data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}
