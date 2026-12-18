provider "aws" {
  region = var.region

  # Garde-fou : refuse de tourner sur un autre compte que celui du projet.
  allowed_account_ids = ["791977518530"]

  default_tags {
    tags = {
      Project   = "gen-archi"
      Stack     = "platform3"
      ManagedBy = "terraform"
    }
  }
}
