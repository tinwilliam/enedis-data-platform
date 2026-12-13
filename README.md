![Python](https://img.shields.io/badge/Python_3.13-3776AB?style=for-the-badge&logo=python&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white)
![Docker Compose](https://img.shields.io/badge/Docker_Compose-2496ED?style=for-the-badge&logo=docker&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL_17-4169E1?style=for-the-badge&logo=postgresql&logoColor=white)
![dbt](https://img.shields.io/badge/dbt_1.12-FF694B?style=for-the-badge&logo=dbt&logoColor=white)
![Prometheus](https://img.shields.io/badge/Prometheus-E6522C?style=for-the-badge&logo=prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/Grafana-F46800?style=for-the-badge&logo=grafana&logoColor=white)
![GitHub](https://img.shields.io/badge/GitHub-181717?style=for-the-badge&logo=github&logoColor=white)

# enedis-data-platform — Une plateforme de données de bout en bout sur l'open data Enedis

Construction pas à pas d'une plateforme de données complète sur les données de consommation électrique d'Enedis : ingestion, stockage, transformation, tests de qualité, supervision, puis passage sur le cloud. Chaque brique est réalisée sous forme d'un kata court, mesuré et documenté, avec ses choix d'architecture justifiés dans des ADR.

## État d'avancement

| Brique | Contenu | État |
| --- | --- | --- |
| **Kata 1 — Ingestion** | Job Python idempotent (API Enedis → Parquet), image Docker optimisée en 7 étapes, exploration du bronze | Terminé |
| **Kata 2 — Plateforme en une commande** | Stack docker compose : Postgres, ingestion, chargement, dbt (silver et gold en étoile), Prometheus et Grafana, lancée par `make` | Terminé |
| Kata 3 — CI/CD | GitHub Actions : tests, build, scan des vulnérabilités, publication des images | À venir |
| Cloud | Bronze sur S3, infrastructure en Terraform, Glue et Athena | À venir |

## Architecture du kata 2

```text
                 JOBS BATCH (démarrent, travaillent, s'arrêtent)

  API Enedis ──▶ [ ingest ] ──▶ volume « bronze » (Parquet)                    ✅ étape 1
                     │ réussite
                     ▼
                 [ load ] ──▶ Postgres, schéma raw (historique des versions)   ✅ étape 2
                     │ réussite
                     ▼
                 [ dbt ] ──▶ Postgres : silver (nettoyage) puis gold (étoile)   ✅ étapes 3 et 3b

                 SERVICES PERMANENTS (tournent en continu, avec healthcheck)

  [ postgres ] ◀── [ postgres-exporter ] ◀── [ prometheus ] ◀── [ grafana ]
   ✅ étape 0                        ✅ étape 4
```

Principes retenus :

- **Un service par responsabilité** : l'ingestion ne connaît pas Postgres, le chargement ne connaît pas l'API, dbt ne lit que Postgres. Chaque brique se teste et se relance seule.
- **Le bronze reste en Parquet**, dans un volume nommé partagé ; Postgres en reçoit une copie brute qui garde l'historique des versions.
- **Les jobs s'enchaînent sur leurs codes de sortie** (`service_completed_successfully`), et attendent que Postgres soit réellement prêt (`service_healthy`).
- **Aucun secret dans le dépôt** : identifiants dans un fichier `.env` local, jamais versionné.

## Démarrage rapide

Prérequis : Docker Desktop, Git et `make` (fourni avec les outils de ligne de commande Xcode sur macOS).

```bash
git clone <url-du-dépôt> && cd enedis-data-platform
cp .env.example .env               # puis choisis tes mots de passe dans .env
make                               # images, services, puis ingest → load → dbt
```

`make` construit les images (leurs tests unitaires tournent pendant le build), démarre Postgres et la supervision, lance la chaîne `ingest → load → dbt`, puis affiche l'état des services et leurs adresses. La chaîne s'arrête au premier job en échec. `make help` liste les autres commandes (`make docs`, `make logs`, `make down`, `make clean`…).

Les jobs sont idempotents : relancer `make` ne télécharge rien tant qu'Enedis n'a pas publié de nouvelle version, et ne recharge pas une version déjà présente dans Postgres.

### Les couches silver et gold (dbt)

Le projet `transform/` suit l'architecture médaillon :

| Couche | Où | Contenu |
| --- | --- | --- |
| Bronze | volume `bronze` (Parquet), schéma `raw` | copie fidèle de l'API, toutes les versions |
| Silver | schéma `silver` | dernière version, colonnes typées et renommées, référentiel des catégories |
| Gold | schéma `gold` | modèle en étoile et agrégat, prêts pour l'analyse |

```text
                         dim_categorie
                               │
   dim_annee ───────── fct_consommation ───────── dim_region
                               │
                          dim_secteur
```

La table de faits a pour grain une ligne par année × région × catégorie × secteur ; une seconde table de faits (thermosensibilité résidentielle) partage les dimensions année et région, et `agg_conso_region_annee` fournit un agrégat prêt pour un tableau de bord.

Les 40 tests vérifient deux choses : en silver, les constats de l'exploration du bronze (12 régions chaque année, total = sites × moyenne, rupture de 2018…) ; en gold, l'intégrité de l'étoile (clés uniques, chaque clé de fait présente dans sa dimension, agrégat égal aux faits). Sur les données réelles, tous passent. Si une future publication d'Enedis en casse un, `dbt` s'arrête avec le code 1 et la donnée fausse ne se propage pas.

### Supervision

Postgres est supervisé par postgres-exporter, Prometheus et Grafana, configurés entièrement par fichiers (`observability/`) : la source de données et le tableau de bord « Enedis — Postgres » sont créés au démarrage, sans aucun clic. Le tableau de bord montre la disponibilité de la base, sa taille, ses connexions, ses transactions et le nombre de lignes de chaque table gold. Le test de panne est fait : base arrêtée, le voyant passe à « ARRÊTÉ » en moins d'une minute.

| Outil | Adresse |
| --- | --- |
| Grafana | http://localhost:3000 (utilisateur `admin`) |
| Prometheus | http://localhost:9090 |
| Documentation dbt et lignage | http://localhost:8080 (à la demande, voir le journal du kata 2) |
| Postgres | `localhost:${POSTGRES_HOST_PORT}`, avec un client SQL |

### Configuration (`.env`)

| Variable | Rôle | Exemple |
| --- | --- | --- |
| `POSTGRES_DB` | Nom de la base | `enedis` |
| `POSTGRES_USER` | Utilisateur | `enedis` |
| `POSTGRES_PASSWORD` | Mot de passe (à choisir) | — |
| `POSTGRES_HOST_PORT` | Port publié sur la machine hôte | `15432` |
| `DATASET_ID` | Jeu de données Enedis à ingérer | `consommation-electrique-par-secteur-dactivite-region` |
| `GRAFANA_ADMIN_PASSWORD` | Mot de passe de l'administrateur Grafana (à choisir, lu au premier démarrage) | — |
| `PROMETHEUS_HOST_PORT` | Port publié de Prometheus | `9090` |
| `GRAFANA_HOST_PORT` | Port publié de Grafana | `3000` |

Depuis la machine hôte (client SQL, notebook), Postgres est joignable sur `localhost:${POSTGRES_HOST_PORT}`. Entre conteneurs, il l'est sur `postgres:5432`.

## Structure du dépôt

```text
enedis-data-platform/
├── compose.yaml              # la stack : postgres, ingest, load, dbt, exporter, Prometheus, Grafana
├── Makefile                  # make, make help : toutes les commandes du quotidien
├── .env.example              # variables à recopier dans .env
├── ingestion/                # kata 1 : job d'ingestion, Dockerfile, tests, notebook d'exploration
│   ├── README.md
│   └── docs/                 # journal du kata 1 et ADR 0001
├── load/                     # kata 2 : job de chargement bronze → Postgres, Dockerfile, tests
├── transform/                # kata 2 : projet dbt (silver, gold en étoile, tests de qualité) et son image
├── observability/            # kata 2 : configuration Prometheus et Grafana (provisioning, tableau de bord)
└── docs/
    ├── kata-compose.md       # journal du kata 2
    └── adr/0002-stack-compose.md   # choix d'architecture de la stack
```

## Documentation

- [`ingestion/README.md`](ingestion/README.md) : le job d'ingestion, ses résultats et l'exploration du bronze.
- [`ingestion/docs/kata-dockerfile.md`](ingestion/docs/kata-dockerfile.md) : journal du kata 1, de 1 740 Mo à 449 Mo.
- [`ingestion/docs/adr/0001-image-docker-ingestion.md`](ingestion/docs/adr/0001-image-docker-ingestion.md) : choix de l'image Docker.
- [`docs/kata-compose.md`](docs/kata-compose.md) : journal du kata 2, étape par étape, avec les pièges rencontrés.
- [`docs/adr/0002-stack-compose.md`](docs/adr/0002-stack-compose.md) : choix d'architecture de la plateforme et leurs limites.