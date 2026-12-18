# Architecture de Platform 3 : Mini-Moodle en cloud natif

Platform 3 (P3) déploie l'image Mini-Moodle sur AWS, à Paris (`eu-west-3`), sur **deux zones de disponibilité**. Le calcul tourne sur des tâches ECS Fargate jetables. La base, la file de messages, le stockage objet et les mails sont des **services managés**. Quand un élément casse, la plateforme le remplace sans intervention humaine.

En une phrase : **en P2, quand ça casse, un humain répare ; en P3, c'est remplacé tout seul.**

Les raisons de chaque choix et les alternatives écartées sont dans [`DECISIONS-P3.md`](DECISIONS-P3.md). Le schéma détaillé est dans l'artefact « Architecture Platform 3 ».

## Vue d'ensemble

```mermaid
flowchart TB
    U[Utilisateurs] -->|HTTP :80| ALB
    GH[(ghcr.io<br/>image par digest)] -.->|pull| WEB & WRK

    subgraph AWS["AWS eu-west-3"]
        subgraph VPC["VPC 10.30.0.0/16, zones A et B"]
            subgraph PUB["Subnets publics (un par zone)"]
                ALB[Application Load Balancer]
                WEB[Service web<br/>2 à N tâches Fargate<br/>init : migrate]
                WRK[Service worker<br/>tâches Fargate]
                JOB[Tâches ponctuelles<br/>close-due, archive-closed]
            end
            subgraph PRIV["Subnets privés (un par zone)"]
                RDS[(RDS PostgreSQL<br/>standby Multi-AZ pour la démo)]
                MQ[(Amazon MQ RabbitMQ 4<br/>cluster de 3 brokers)]
            end
        end
        S3[(S3 : bucket principal<br/>et bucket d'archive)]
        SSM[SSM Parameter Store]
        SES[SES sandbox, SMTP]
        EB[EventBridge Scheduler]
        CW[CloudWatch]
    end

    ALB --> WEB
    WEB & WRK --> RDS
    WEB & WRK -->|AMQPS :5671| MQ
    WEB & WRK --> S3
    WRK --> SES
    SSM -.->|secrets injectés| WEB & WRK
    EB -->|RunTask| JOB
    WEB & WRK -.->|logs| CW
```

Une requête suit ce chemin :

1. L'utilisateur appelle l'URL de l'ALB en HTTP.
2. L'ALB envoie la requête vers une tâche `web` en bonne santé, dans l'une ou l'autre zone. Il le sait grâce à la sonde `/api/health`.
3. La tâche `web` lit et écrit en base (RDS), dépose les fichiers dans S3 et publie des messages dans Amazon MQ.
4. Une tâche `worker` consomme ces messages : validation des rendus, envoi des mails par SES.

## Les briques, axe par axe

### Calcul

| Process | Service | Nombre | Rôle |
| --- | --- | --- | --- |
| `web` | Service ECS Fargate | 2 à N tâches, réparties sur les deux zones | API et front, sans état. L'autoscaling ajoute des tâches quand la charge monte. |
| `worker` | Service ECS Fargate | 2 tâches | Consomme la file, applique les retries, envoie les mails. |
| `migrate` | Conteneur d'init de la tâche `web` | une fois par démarrage de tâche | Met le schéma de la base à jour avant que `web` démarre. |
| `close-due`, `archive-closed` | Tâche ECS ponctuelle | à la demande | Lancées à intervalle régulier par EventBridge Scheduler. |

Les tâches sont **jetables** : leur racine est en lecture seule, et seul `/tmp` (`TMP_DIR`) est inscriptible, sur un volume éphémère de la tâche (Fargate n'a pas de tmpfs). Elles n'ont rien à sauvegarder. Une tâche perdue est simplement remplacée par une neuve.

L'image vient directement de ghcr.io, par digest : c'est **le même digest qu'en P2**. Seules les variables d'environnement changent.

### Réseau

- Un VPC `10.30.0.0/16` sur deux zones. Chaque zone a un subnet public et un subnet privé.
- **Pas de NAT Gateway**, pour le budget. Les tâches Fargate sont en subnet public avec une IP publique, qui leur sert à tirer l'image depuis ghcr.io et à joindre les API AWS.
- Les **security groups** se référencent en chaîne : Internet → ALB → tâches → RDS et Amazon MQ. Une tâche n'accepte du trafic que depuis l'ALB. RDS et MQ n'acceptent que les tâches.
- RDS et Amazon MQ sont en subnets privés, sans accès Internet.
- Un endpoint S3 de type gateway, gratuit, fait passer le trafic vers S3 par le réseau AWS plutôt que par Internet.
- **HTTP seul en phase 1** : sans nom de domaine, ACM ne peut pas délivrer de certificat. HTTPS sera ajouté si le groupe prend un domaine commun à P2 et P3.

### Base de données

- **RDS for PostgreSQL**, en subnet privé, accès en TLS (`sslmode=require`).
- Au quotidien, une seule instance. Pour la démo, la variable `rds_multi_az = true` ajoute un **standby dans l'autre zone**, en réplication synchrone. Le Multi-AZ double le prix de l'instance, d'où ce réglage.
- L'URL de connexion (`DATABASE_URL`) est construite par Terraform à partir d'un mot de passe généré (`random_password`). Elle est stockée dans SSM, puis injectée dans les tâches.

### File de messages

- **Amazon MQ for RabbitMQ 4**, en cluster de 3 brokers `mq.m7g.medium`, en subnets privés, joint en `amqps://` sur le port 5671.
- Sur RabbitMQ 4.2, une queue déclarée sans type est **quorum** par défaut, ce qui est le cas de Mini-Moodle. Chaque queue a donc une copie sur chaque broker, et la perte d'un broker ne perd aucun message.
- L'appli a seulement été testée avec des queues classiques : le comportement en quorum reste à valider sur P3.
- Le cluster coûte environ 0,45 $/h. Il n'est allumé que pendant les sessions de test, environ 4 h au total.

### Stockage objet

- **Deux buckets S3** : le principal (rendus et exports) et l'archive.
- Les deux buckets sont versionnés. L'archive a un cycle de vie vers une classe moins chère, mais toujours à accès immédiat, car l'appli télécharge directement les rendus archivés. Object Lock est possible sur l'archive.
- Les tâches accèdent à S3 par leur **rôle IAM**, sans aucune clé d'accès.

### Mails

- **SES en sandbox**, par son interface SMTP (port 587, STARTTLS). En sandbox, SES n'envoie qu'à des adresses vérifiées, et 200 mails par jour au maximum.
- Le mot de passe SMTP est dérivé d'un utilisateur IAM dédié. C'est la seule clé d'accès de P3, et elle est stockée dans le state chiffré.

### Secrets et configuration

- Les secrets (`JWT_SECRET`, `DATABASE_URL`, `AMQP_URL`, mot de passe SMTP) sont générés par Terraform, stockés dans **SSM Parameter Store** et injectés par ECS au démarrage des tâches.
- Aucun secret dans le repo ni dans les fichiers de configuration.
- `JWT_SECRET` est le même pour toutes les tâches `web`.

### Planification

**EventBridge Scheduler** lance `close-due` et `archive-closed` sous forme de tâches ECS ponctuelles. C'est l'équivalent du `cron` sur une VM en P2, mais sans serveur à maintenir.

### Haute disponibilité

| Élément | Comment il survit à une panne |
| --- | --- |
| ALB | Service managé, présent dans les deux zones. |
| `web` | Au moins 2 tâches sur deux zones ; ECS remplace une tâche morte. |
| `worker` | 2 tâches ; un message non acquitté est redistribué à l'autre. |
| RDS | Standby Multi-AZ qui prend le relais (pendant la démo). |
| Amazon MQ | 3 brokers ; les queues quorum ont une copie sur chacun. |
| S3, SSM, SES, EventBridge | Services régionaux, redondés sur plusieurs zones par AWS. |

### Gestion des pannes

| Panne | Réaction automatique | Effet pour l'utilisateur |
| --- | --- | --- |
| Une tâche `web` meurt | L'ALB la retire après deux sondes ratées, les autres servent le trafic, ECS en relance une. | Quelques erreurs, moins de 20 s |
| Un `worker` meurt | Le message en cours est redistribué à l'autre worker ; ECS relance le worker perdu. | Aucune perte, un peu de retard sur les validations |
| Une zone tombe (simulée) | L'ALB évite la zone, ECS relance les tâches dans l'autre, RDS bascule si besoin. | Quelques secondes à 2 min |
| RDS primaire en panne | Le standby devient primaire, le nom DNS de la base suit. | 1 à 2 min, `/api/ready` en 503 |
| Un broker MQ tombe | Les deux autres continuent ; AWS relance le broker perdu. | Quelques secondes, le client AMQP se reconnecte |
| Pic de charge | L'autoscaling ajoute des tâches `web`, puis les retire. | Latence contenue |

Ces durées sont des ordres de grandeur, à mesurer pendant les tests avec `make watch`.

### Mises à jour

Une nouvelle version, c'est une **nouvelle révision de la définition de tâche**, avec un autre digest d'image ou une autre configuration. ECS remplace les tâches une à une : il démarre les nouvelles, attend qu'elles soient saines, puis arrête les anciennes. Le service ne coupe pas. En P2, au contraire, on met à jour les VM en place.

Pour un arrêt propre, chaque tâche a jusqu'à 30 s pour finir son travail après `SIGTERM`. L'ALB attend au moins aussi longtemps avant de la retirer.

### Sauvegardes

- **RDS** : sauvegardes automatiques, restauration à un instant donné.
- **S3** : versioning sur les deux buckets, Object Lock possible sur l'archive.
- **Amazon MQ** : messages persistants, répliqués sur les 3 brokers.
- **Tâches** : rien à sauvegarder.

Il n'y a pas de plan de sauvegarde à planifier ni à vérifier à la main : la protection fait partie des services.

### Supervision

- Les logs des tâches partent dans **CloudWatch Logs**.
- Des alarmes CloudWatch surveillent les erreurs 5xx de l'ALB et la sonde `/api/ready`.
- La remédiation est automatique : une alarme sert à informer, pas à déclencher une réparation manuelle.
- Encore à décider : la destination des alarmes (SNS par mail ?) et l'activation de Container Insights, qui coûte un peu.

## Ce qui distingue P3 de P2

| Axe | P2 : datacenter virtuel | P3 : cloud natif |
| --- | --- | --- |
| Zones | Une seule | Deux |
| Calcul | VM EC2 durables | Tâches Fargate jetables |
| Base, file, stockage, mails | Installés sur des VM | Services managés |
| Mise à l'échelle | Verticale : on agrandit la VM | Horizontale : on ajoute des tâches |
| Panne | Alarme, puis un humain suit une procédure | Remplacement automatique |
| Mise à jour | Patch en place des VM | Nouvelle révision, déploiement progressif |
| Secrets | Fichiers sur les VM | SSM, injectés par ECS |
| Accès à S3 | Clés du serveur S3 | Rôle IAM, sans clé |
| Sauvegardes | `pg_dump` et snapshots planifiés | Intégrées aux services |

## Coût et exploitation

- L'ALB, RDS, Amazon MQ, Fargate et les IP publiques sont facturés à l'heure. Toute la plateforme tourne autour de 0,6 $/h, dont 0,45 $ pour Amazon MQ.
- **`terraform destroy` en fin de séance.** Un destroy oublié coûte environ 14 $ par jour, sur un budget de 100 $ pour tout le groupe.
- Toute la plateforme se détruit et se recrée avec Terraform. Le state est dans le bucket du socle commun (`gen-archi-tfstate-791977518530`, clé `platform3/terraform.tfstate`), verrouillé et chiffré.

## Points encore ouverts

- Valider les queues quorum : `make smoke` et les pannes broker et worker sur P3.
- Vérifier comment les 3 brokers se répartissent sur nos 2 zones.
- Choisir les adresses SES à vérifier et le `MAIL_FROM`.
- Choisir la métrique de l'autoscaling : CPU ou requêtes par cible.
- Choisir comment simuler la perte d'une zone : NACL ou AWS FIS.
- Choisir la destination des alarmes.
