variable "region" {
  description = "Région AWS du projet (pas de multi-région)."
  type        = string
  default     = "eu-west-3"
}

variable "vpc_cidr" {
  description = "Plage réseau du VPC P3 (convention commune : 10.30.0.0/16)."
  type        = string
  default     = "10.30.0.0/16"
}

variable "app_image" {
  description = "Image Mini-Moodle, toujours référencée par digest (même digest que P2)."
  type        = string
  default     = "ghcr.io/thibaultbriens/mini-moodle@sha256:d4f033025d12eefcd339e9e4bf957aed18ff9ae8b22cd94d7081e2f1cad4066a"

  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.app_image))
    error_message = "L'image doit être référencée par digest (…@sha256:<64 hex>), jamais par tag."
  }
}

variable "rds_multi_az" {
  description = "Standby Multi-AZ pour RDS. false au quotidien, true le temps de la démo de bascule (double le prix)."
  type        = bool
  default     = false
}

variable "mq_enabled" {
  description = "Crée le cluster Amazon MQ (environ 0,45 $/h). Si false, AMQP_URL pointe vers un broker inexistant : les tâches démarrent mais /api/ready reste en 503."
  type        = bool
  default     = true
}

variable "mail_from" {
  description = "Adresse d'expédition (MAIL_FROM). En sandbox SES, elle doit figurer dans ses_verified_emails."
  type        = string
  default     = "noreply@example.org"
}

variable "ses_verified_emails" {
  description = "Adresses à vérifier dans SES (expéditeur et destinataires de la démo). SES envoie un mail de confirmation à chacune."
  type        = list(string)
  default     = []
}

variable "web_desired_count" {
  description = "Nombre initial de tâches web (au moins 2 : une par zone)."
  type        = number
  default     = 2
}

variable "web_max_count" {
  description = "Plafond de l'autoscaling du service web."
  type        = number
  default     = 6
}

variable "worker_desired_count" {
  description = "Nombre de tâches worker."
  type        = number
  default     = 2
}

variable "alarm_email" {
  description = "Adresse qui reçoit les alarmes (abonnement SNS à confirmer par mail). Vide = pas d'abonnement."
  type        = string
  default     = ""
}
