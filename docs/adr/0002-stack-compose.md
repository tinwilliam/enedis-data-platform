# ADR 0002 — Une plateforme de données locale orchestrée par docker compose

- **Statut :** accepté
- **Date :** 2026-12-13
- **Contexte du kata :** kata 2, « La plateforme en une commande »

## Contexte

Le kata 1 a produit un job d'ingestion conteneurisé (API Enedis → Parquet). Il fallait ensuite construire autour de lui une plateforme complète (stockage, transformation, tests de qualité, supervision) qui réponde à quatre exigences :

1. **Reproductible** : un clone neuf, un fichier `.env`, une commande, et la plateforme est identique sur n'importe quelle machine équipée de Docker.
2. **Fiable** : une donnée fausse ne doit jamais atteindre la couche consommée par les utilisateurs.
3. **Observable** : savoir si la base est disponible et ce qu'elle contient, sans s'y connecter.
4. **Simple à faire tourner sur un poste de développeur**, sans compte cloud ni cluster.

## Décisions

### 1. docker compose comme orchestrateur local

Toute la stack est décrite dans un seul `compose.yaml` : trois jobs batch (`ingest`, `load`, `dbt`) et quatre services permanents (`postgres`, `postgres-exporter`, `prometheus`, `grafana`). Un `Makefile` regroupe les commandes : `make` construit les images, démarre les services, puis lance la chaîne de jobs.

### 2. Un service par responsabilité, enchaînés par leurs codes de sortie

`ingest` ne connaît pas Postgres, `load` ne connaît pas l'API, `dbt` ne lit que Postgres. Ils s'enchaînent avec `depends_on` :

```text
postgres (service_healthy) ──┐
ingest (service_completed_successfully) ──▶ load (service_completed_successfully) ──▶ dbt
```

Chaque job renvoie 0 en cas de succès et 1 en cas d'échec : le premier échec arrête la chaîne.

### 3. Architecture médaillon sur Postgres

| Couche | Emplacement | Rôle |
| --- | --- | --- |
| Bronze | volume `bronze` (Parquet, une partition par version), puis schéma `raw` | copie fidèle de la source, toutes les versions conservées |
| Silver | schéma `silver` (dbt, vues) | dernière version, typée, renommée ; constats de l'exploration testés ici |
| Gold | schéma `gold` (dbt, tables) | modèle en étoile et agrégats ; intégrité référentielle testée ici |

Les jobs `ingest` et `load` sont idempotents : relancés sans nouvelle publication d'Enedis, ils ne font rien.

### 4. Des images construites par le projet, des versions toujours épinglées

Les images `ingest`, `load` et `dbt` sont construites à partir d'une base Python figée par digest, avec des dépendances épinglées, un utilisateur non-root et des tests unitaires exécutés pendant le build. L'image dbt est construite plutôt que téléchargée, car l'image officielle n'est plus publiée au-delà de la version 1.9. Les images tierces (Postgres, exporter, Prometheus, Grafana) sont épinglées par version, jamais `latest`.

### 5. Supervision en modèle pull, configurée par fichiers

postgres-exporter traduit les statistiques de Postgres en métriques, Prometheus les collecte toutes les 15 secondes, Grafana les affiche. La source de données et le tableau de bord sont provisionnés depuis `observability/`, montés en lecture seule : aucune configuration ne se fait par l'interface.

### 6. Secrets dans un fichier `.env` local

Identifiants et mots de passe sont lus dans `.env`, ignoré par Git. `.env.example`, versionné, ne contient que des valeurs fictives.

## Conséquences

**Ce que l'on gagne :**

- Une plateforme complète qui démarre en une commande, testée depuis un clone neuf.
- Des données fausses bloquées avant la couche gold : 40 tests dbt, dont chaque test de constat est relié à l'exploration du bronze.
- Des briques indépendantes, testables et relançables seules ; un historique complet des versions de la source dans `raw`.

**Les limites assumées :**

- **compose n'est pas un ordonnanceur** : pas de planification, pas de nouvelle tentative automatique, pas d'alerte sur l'échec d'un job. Le lancement reste manuel (`make pipeline`).
- **Les secrets sont en clair** dans `.env` et visibles avec `docker inspect`, puisqu'ils deviennent des variables d'environnement. Acceptable sur un poste de développeur, pas en production.
- **Les jobs batch ne sont pas supervisés** : Prometheus interroge des services permanents, alors qu'un job ne vit qu'une minute.
- **Une seule machine** : pas de haute disponibilité, et Postgres n'est pas conçu pour de très gros volumes analytiques.

## Alternatives écartées

| Alternative | Pourquoi pas maintenant |
| --- | --- |
| Kubernetes (même local, avec kind ou minikube) | complexité disproportionnée pour une plateforme mono-poste ; à étudier une fois les briques stabilisées |
| Airflow ou Dagster pour orchestrer | apporte planification et reprises, mais ajoute plusieurs services ; `depends_on` suffit pour une chaîne linéaire de trois jobs |
| Lire le Parquet directement avec DuckDB au lieu de Postgres | plus léger, mais le kata visait une base relationnelle supervisée, plus proche d'un environnement d'entreprise |
| Un tableau de bord Grafana importé de la communauté | ses variables de source à remplir à l'import cassent le provisioning automatique |

## Évolutions prévues

- **Secrets** : rubrique `secrets:` de compose (montés comme fichiers), puis un gestionnaire de secrets dans le cloud (AWS Secrets Manager).
- **Ordonnancement** : un orchestrateur (Airflow ou Dagster) quand il faudra planifier et relancer automatiquement.
- **Supervision des jobs** : un Pushgateway, vers lequel chaque job pousse sa durée, ses lignes traitées et l'heure de son dernier succès.
- **Cloud** : bronze sur S3, infrastructure en Terraform, catalogue Glue et requêtes Athena.
- **CI/CD (kata 3)** : tests, build, scan des vulnérabilités et publication des images à chaque push.
