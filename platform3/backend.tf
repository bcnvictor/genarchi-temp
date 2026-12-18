# State de P3 dans le bucket partagé créé par bootstrap/.
# Clé propre à P3 : jamais bootstrap/terraform.tfstate ni platform2/terraform.tfstate.
terraform {
  backend "s3" {
    bucket       = "gen-archi-tfstate-791977518530"
    key          = "platform3/terraform.tfstate"
    region       = "eu-west-3"
    use_lockfile = true
    encrypt      = true
  }
}
