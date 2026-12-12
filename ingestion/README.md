# enedis-ingest — Ingestion open data Enedis, conteneurisée pour la production

Job batch Python qui récupère un jeu de données de l'open data Enedis, ajoute des métadonnées d'ingestion et l'écrit en Parquet dans une couche **bronze**, partitionnée par version publiée. Le job est **idempotent**, testé, et packagé dans une image Docker optimisée étape par étape.

> Premier projet du fil rouge `enedis-data-platform` : construire une plateforme de données de bout en bout (ingestion, médaillon, orchestration, CI/CD, infrastructure as code) sur les données de consommation électrique d'Enedis.


## Technologies utilisées

![Python](https://img.shields.io/badge/Python_3.13-3776AB?style=for-the-badge&logo=python&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white)
![pandas](https://img.shields.io/badge/pandas-150458?style=for-the-badge&logo=pandas&logoColor=white)
![pytest](https://img.shields.io/badge/pytest-0A9EDC?style=for-the-badge&logo=pytest&logoColor=white)
![Jupyter](https://img.shields.io/badge/Jupyter-F37626?style=for-the-badge&logo=jupyter&logoColor=white)
![GitHub](https://img.shields.io/badge/GitHub-181717?style=for-the-badge&logo=github&logoColor=white)


## Résultats

L'image a été construite en 7 étapes, chacune mesurée et commitée (tags Git `etape-0` à `etape-6`).

| Étape | Taille | Rebuild* | Couches | Vulnérabilités critiques / hautes** |
| --- | --- | --- | --- | --- |
| 0 — Dockerfile naïf | 1 740 Mo | 346 s | 10 | 5 / 494 |
| 1 — Image `slim` + `.dockerignore` | 505 Mo | 98 s | 7 | 0 / 62 |
| 2 — Dépendances avant le code | 433 Mo | 5 s | 8 | 0 / 62 |
| 3 — Variables d'environnement Python | 424 Mo | 2 s | 8 | 0 / 62 |
| 4 — Utilisateur non-root | 424 Mo | 3 s | 9 | 0 / 62 |
| 5 — Multi-stage avec tests obligatoires | 435 Mo | 2 s | 9 | 0 / 62 |
| 6 — Prête pour la production | 449 Mo | 3 s | 9 | 0 / 61 |

\* Temps de reconstruction après modification d'une ligne de code. \*\* Scan Trivy, sévérités CRITICAL et HIGH.

**Image 4 fois plus légère, rebuild 115 fois plus rapide, aucune faille critique.** L'image finale offre aussi des garanties qui ne se lisent pas dans le tableau :

- elle tourne avec un utilisateur sans privilèges, qui ne peut écrire que dans `/data` ;
- aucune image ne peut être produite si les tests échouent ;
- l'image de base est figée par digest, et chaque image est traçable jusqu'à son commit ;
- toute erreur se traduit par un code de sortie non nul, lisible par un orchestrateur.

Le détail de chaque étape est dans [`docs/kata-dockerfile.md`](docs/kata-dockerfile.md), et les choix d'architecture dans [l'ADR 0001](docs/adr/0001-image-docker-ingestion.md).

## Fonctionnement

```text
API open data Enedis (Data Fair)
        │  1. GET /datasets/{id}         → version publiée (finalizedAt)
        │  2. version déjà ingérée ?     → oui : arrêt, rien à faire
        │  3. GET /datasets/{id}/lines   → lecture paginée (curseur `next`)
        ▼
ingest.py ── contrôle du nombre de lignes ── ajout _source, _version, _ingested_at
        ▼
data/bronze/{dataset_id}/version={finalizedAt}/data.parquet   (écriture atomique)
```

### Choix de conception

- **Configuration uniquement par variables d'environnement** (principe 12-factor) : le même code tourne en local, dans Docker, dans Airflow ou sur AWS.
- **Partition par version publiée** plutôt que par date d'ingestion : le job est idempotent. Relancé dix fois, il n'écrit qu'une fois par version publiée par Enedis, et ne modifie jamais une version déjà écrite.
- **Contrôle du nombre de lignes et écriture atomique** (fichier temporaire puis renommage) : un chargement incomplet fait échouer le job au lieu de laisser un fichier tronqué dans le bronze.

### Limites connues

- **Pas de rattrapage possible** : l'API ne sert que la version actuelle. L'historique commence au premier lancement du job, qui doit donc tourner régulièrement. Le bronze est la seule copie de l'historique.
- **Mise à jour pendant la lecture** : si Enedis publie une version pendant la pagination, le job pourrait mélanger deux versions. Parade prévue : relire `finalizedAt` après la dernière page.
- **Pas de réingestion volontaire** d'une version existante. Option envisagée : `FORCE_REINGEST=true`.
- **Écriture atomique sur S3** : `rename` n'existe pas sur S3. Il faudra un marqueur `_SUCCESS` lors du passage sur AWS.

## Démarrage rapide

### Prérequis

Python 3.13, Docker (Docker Desktop sur macOS), Git.

### En local

```bash
cd ingestion
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements-dev.txt

pytest -q

DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
OUTPUT_DIR=./data/bronze \
python src/ingest.py
```

`OUTPUT_DIR` est indispensable hors de Docker : par défaut, le script écrit dans `/data`, le chemin prévu dans le conteneur.

### Avec Docker

```bash
# Construction (les tests tournent pendant le build)
docker build \
  --build-arg VERSION=0.6.0 \
  --build-arg GIT_SHA=$(git rev-parse --short HEAD) \
  -t enedis-ingest:0.6.0 .

# Exécution
docker run --rm \
  -e DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
  -v "$(pwd)/data:/data" \
  enedis-ingest:0.6.0

# Scan des vulnérabilités (Trivy lancé en conteneur, sans installation)
docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:0.6.0
```

Le premier lancement télécharge les 9 168 lignes. Le second répond `Version … déjà ingérée : rien à faire`.

### Configuration

| Variable | Obligatoire | Défaut | Rôle |
| --- | --- | --- | --- |
| `DATASET_ID` | oui | — | Identifiant du jeu de données Enedis |
| `OUTPUT_DIR` | non | `/data/bronze` | Racine de la couche bronze |
| `ENEDIS_BASE_URL` | non | `https://opendata.enedis.fr/data-fair/api/v1/datasets` | Base de l'API |
| `PAGE_SIZE` | non | `1000` | Lignes par page |
| `LOG_LEVEL` | non | `INFO` | Niveau de log |

Aucune clé d'API n'est nécessaire : le jeu de données est public. Une éventuelle clé passerait par une variable d'environnement, jamais par le code ni l'image.

## Le jeu de données et son exploration

[`consommation-electrique-par-secteur-dactivite-region`](https://opendata.enedis.fr/datasets/consommation-electrique-par-secteur-dactivite-region) : consommation électrique annuelle du réseau Enedis par catégorie de clients (résidentiel, professionnels, entreprises), secteur d'activité et région, de 2011 à 2025. Volume volontairement faible (9 168 lignes) pour garder des tests rapides ; passer à la maille commune ne demande que de changer `DATASET_ID`.

Observations utiles pour la suite (couche silver et qualité de données) coté API :
- **Jeu virtuel:** (`isVirtual: true`) qui assemble deux jeux « enfants » et exclut le total national (`code_region = Fr`), sans fichier propre, d'où une lecture par `/lines`. 
- **Pagination par curseur** (`after=…`) évite doublons et ligne sautée si les données changent pendant la lecture. Le script suit le lien `next` sans jamais reconstruire l'URL.
- **Schéma variable** : `code_secteur_naf2` est absent de certaines lignes.
- **Colonnes techniques** Data Fair (`_id`, `_i`, `_rand`, `_score`) : conservées en bronze, à retirer en silver.
- **Types et valeurs à contrôler** : `annee` est publiée en texte ; `code_grand_secteur` peut valoir `INCONNU` ; `nombre_de_mailles_secretisees` reflète le secret statistique.

Le bronze a ensuite été exploré dans [`notebooks/exploration_bronze.ipynb`](notebooks/exploration_bronze.ipynb) avant toute transformation. Principaux constats :

- **Une rupture de série en 2018, due au découpage et non à la consommation.** Jusqu'en 2017, les petits professionnels forment un seul secteur (≈ 41 TWh) ; à partir de 2018, ils sont ventilés entre tertiaire, agriculture, industrie et secteur inconnu. Par grand secteur, le tertiaire semble bondir de 30 % ; par catégorie de clients, aucune rupture. Les analyses pluriannuelles doivent donc se faire par catégorie.
- **Une table large qui mélange trois natures de données** (45 colonnes) : la consommation, toutes catégories ; la thermosensibilité, résidentiel seulement et 9 années ; des attributs régionaux de logement et de population, recopiés sur les lignes. La couche silver les séparera en une table de faits et des tables de dimension.
- **Une qualité élevée sur l'essentiel** : clé (année, région, catégorie, secteur, NAF) unique, aucun doublon, aucune valeur négative, et `conso_totale_mwh = nb_sites × conso_moyenne_mwh` sur 100 % des lignes.
- **Des limites à documenter** : `annee` publiée en texte ; secret statistique sur 1,4 % des lignes (totaux sous-estimés) ; une anomalie de double comptage possible, mesurée à moins de 0,001 % du total ; et une couverture limitée au réseau Enedis (sans les sites raccordés à RTE ni les distributeurs locaux).

## Structure

```text
ingestion/
├── src/ingest.py              # job d'ingestion
├── tests/test_ingest.py       # tests unitaires (pytest)
├── pytest.ini                 # pythonpath = src
├── requirements.txt           # dépendances de production, épinglées
├── requirements-dev.txt       # outils de développement : pytest, jupyterlab, matplotlib
├── notebooks/
│   └── exploration_bronze.ipynb   # exploration du bronze et constats pour la silver
├── Dockerfile                 # build multi-stage deps / test / runtime
├── .dockerignore
├── .gitignore
└── docs/
    ├── kata-dockerfile.md     # journal détaillé des 7 étapes, pour refaire le kata
    └── adr/0001-image-docker-ingestion.md
```

## Prochaines étapes

1. **Kata 2** : stack `docker compose` (Postgres, ce job, dbt, Prometheus et Grafana) lancée en une commande.
2. **Kata 3** : CI GitHub Actions (lint, tests, build, scan Trivy, publication de l'image).
3. Passage sur AWS : bronze sur S3, infrastructure en Terraform, catalogue Glue et requêtes Athena.
4. Agrégats de consommation à la demi-heure : chargement incrémental, backfills, puis simulation de flux en streaming.
