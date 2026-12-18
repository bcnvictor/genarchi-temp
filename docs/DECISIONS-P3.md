# Décisions d'architecture : Platform 3

Chaque décision indique ce qui est retenu, pourquoi, et ce qui a été écarté. Ces notes servent au comparatif P2 / P3.

Dernière mise à jour : 2026-12-18.

| # | Sujet | Décision | Statut |
| --- | --- | --- | --- |
| D1 | Broker AMQP | Amazon MQ RabbitMQ 4.x en cluster de 3 brokers (`mq.m7g.medium`), allumé seulement pendant les sessions de test | Retenue, queues quorum à valider en test |
| D2 | Base de données | RDS PostgreSQL, Multi-AZ piloté par la variable `rds_multi_az` (`false` par défaut, `true` pour la démo) | Retenue |
| D3 | Mails | SES en sandbox par SMTP, avec quelques adresses vérifiées | Retenue, adresses et `MAIL_FROM` à choisir |
| D4 | `migrate` | Conteneur d'init dans la tâche `web` (`dependsOn` condition `SUCCESS`) | Retenue |
| D5 | Entrée HTTP | HTTP seul sur le nom DNS de l'ALB en phase 1 ; HTTPS (ACM) si le groupe prend un domaine | Retenue pour la phase 1 |
| D6 | Image | Tirée directement depuis ghcr.io, par digest, par les tâches en subnet public | Retenue |
| D7 | Arborescence | `platform3/` en fichiers à plat par domaine (`network.tf`, `ecs.tf`, `rds.tf`…), sans modules | Retenue |
| D8 | Architecture CPU | Tâches Fargate en ARM64 (Graviton), l'image étant multi-arch | Retenue |
| D9 | Écriture locale | `/tmp` est un volume éphémère de la tâche (Fargate n'a pas de tmpfs), racine en lecture seule | Retenue, droits d'écriture à vérifier au premier démarrage |
| D10 | Planification | Une définition de tâche `job`, commande surchargée par EventBridge Scheduler : `close-due` toutes les 5 min, `archive-closed` toutes les heures | Retenue |
| D11 | Autoscaling `web` | Suivi de cible sur le CPU moyen (60 %), de 2 à 6 tâches | Provisoire, à comparer aux requêtes par cible après le test de charge |
| D12 | Alarmes | Topic SNS, abonnement mail optionnel (`alarm_email`) ; alarmes 5xx et cibles malsaines | Retenue |

## D1 : Amazon MQ en cluster de 3 brokers

- **Décision.** Cluster multi-AZ de 3 brokers `mq.m7g.medium`, RabbitMQ 4.x, en subnets privés, `amqps://` sur le port 5671.
- **Pourquoi.** Le broker n'est plus un point unique de défaillance : la perte d'un broker est absorbée par les deux autres, sans intervention. C'est l'opposé direct du RabbitMQ sur une VM de P2.
- **Coût.** Facturation à la seconde, par nœud. Estimation : environ 0,45 $/h pour le cluster, soit moins de 2 $ pour les 4 h cumulées prévues. Un `destroy` oublié coûte environ 11 $ par jour pour MQ seul : détruire après chaque session.
- **Point à valider.** Sur Amazon MQ RabbitMQ 4.2, une queue déclarée sans `x-queue-type` est quorum par défaut, ce qui est le cas de Mini-Moodle. L'appli n'a été testée qu'avec des queues classiques : rejouer `make smoke` et les scénarios de panne broker et worker sur P3.
- **Écarté.** Mono-instance : moins cher, mais le broker redevient un point unique et la démo de panne broker ressemble à celle de P2. RabbitMQ en conteneur sur ECS : pas de service managé, et la persistance des messages poserait problème avec des tâches jetables.

## D2 : RDS Multi-AZ seulement pour la démo

- **Décision.** Variable `rds_multi_az`, `false` au quotidien, passée à `true` le temps de la démo de bascule (`reboot-db-instance --force-failover`).
- **Pourquoi.** Le CLAUDE.md demande que les options coûteuses ne restent allumées que quand elles servent ; le Multi-AZ double le prix de l'instance. Basculer de l'un à l'autre est un simple changement de variable, ce qui montre aussi que la haute dispo P3 se règle dans le code.
- **Écarté.** Multi-AZ permanent : coût doublé sans bénéfice hors démo.

## D3 : SES en sandbox

- **Décision.** Interface SMTP de SES (port 587, `SMTP_STARTTLS=true`), identifiants dérivés d'un utilisateur IAM (`ses_smtp_password_v4`).
- **Pourquoi.** `minimoodle check-config` valide aussi la connexion SMTP : une plateforme « debout » doit avoir un SMTP joignable. SES est le service managé équivalent au Mailpit de P2.
- **Limite assumée.** La clé IAM de l'utilisateur SMTP est une clé longue durée, stockée dans le state chiffré. C'est la seule clé d'accès de P3 ; S3 passe par le rôle de tâche.
- **À faire.** Choisir les adresses à vérifier et le `MAIL_FROM` (sandbox : 200 mails par jour, destinataires vérifiés uniquement).
- **Écarté.** Laisser les mails partir en erreur : `check-config` échouerait, et la notification ne serait pas démontrable.

## D4 : `migrate` en conteneur d'init

- **Décision.** Chaque tâche `web` lance d'abord un conteneur `migrate` ; le conteneur `web` ne démarre que s'il sort avec succès.
- **Pourquoi.** Tout reste dans Terraform, sans script à lancer à la main. `migrate` est idempotent et protégé par un verrou, donc plusieurs tâches qui démarrent en même temps ne se gênent pas.
- **Écarté.** Tâche ponctuelle `aws ecs run-task` lancée par un script avant le déploiement : une étape manuelle de plus, plus proche de P2.

## D5 : HTTP seul en phase 1

- **Décision.** Écouteur HTTP sur le port 80 de l'ALB, URL = nom DNS de l'ALB, injecté dans `PUBLIC_BASE_URL` par Terraform.
- **Pourquoi.** ACM ne délivre pas de certificat pour un nom en `amazonaws.com` ; sans domaine, il n'y a pas de HTTPS valide. L'appli n'en dépend pas (pas de cookie, TLS à la charge de la plateforme).
- **Suite.** Proposer au groupe un domaine commun (`p2.` et `p3.`) pour les phases 2 et 3 : certificat ACM géré en P3 contre Let's Encrypt sur HAProxy en P2, un bon point de comparaison. Ajout prévu : certificat, validation DNS, écouteur 443 avec redirection du 80, enregistrement DNS.

## D6 : image tirée depuis ghcr.io

- **Décision.** Les tâches Fargate, en subnet public avec une IP publique, tirent l'image directement depuis ghcr.io, par digest.
- **Pourquoi.** Le digest est garanti identique à celui de P2, sans étape de copie. L'image est publique : aucun identifiant de registre.
- **Écarté.** Copie dans ECR : une étape de plus, et il faudrait vérifier que le digest n'a pas changé.

## D7 : fichiers à plat

- **Décision.** Un fichier par domaine dans `platform3/`, sans modules Terraform.
- **Pourquoi.** Une seule plateforme, un seul environnement : des modules ajouteraient des couches sans réutilisation.

## D8 à D12 : notes

- **D8.** Graviton est moins cher à l'heure que x86 sur Fargate. À vérifier : le digest de `app_image` doit être celui de l'index multi-arch, pas d'une seule architecture.
- **D9.** Le contrat impose racine en lecture seule et `TMP_DIR` inscriptible. Un volume de tâche monté sur `/tmp` remplace le tmpfs d'une VM. Risque : droits du dossier pour l'utilisateur 10001.
- **D10.** `seed` n'est pas planifié : à lancer une fois pour créer les comptes que `make smoke` utilise (voir « Encore ouvert »).
- **Amazon MQ.** Un cluster RabbitMQ n'accepte qu'un subnet dans la configuration : c'est Amazon MQ qui répartit les 3 brokers. Variable `mq_enabled` pour le détruire sans toucher au reste.

## Encore ouvert

- Lancer `seed` une fois après le premier déploiement, sans le faire à la main hors Terraform (tâche ponctuelle dédiée ?).

- Destination des alarmes (SNS par mail ?) et Container Insights (coût).
- Métrique de l'autoscaling `web` : CPU ou requêtes par cible.
- Simulation de la perte d'une zone : NACL, AWS FIS, ou bascule RDS seule.
- Branches et PR : à décider avec tout le groupe.
