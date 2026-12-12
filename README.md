![Python](https://img.shields.io/badge/Python_3.13-3776AB?style=for-the-badge&logo=python&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white)
![Docker Compose](https://img.shields.io/badge/Docker_Compose-2496ED?style=for-the-badge&logo=docker&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL_17-4169E1?style=for-the-badge&logo=postgresql&logoColor=white)
![GitHub](https://img.shields.io/badge/GitHub-181717?style=for-the-badge&logo=github&logoColor=white)

# enedis-data-platform — Une plateforme de données de bout en bout sur l'open data Enedis

Construction pas à pas d'une plateforme de données complète sur les données de consommation électrique d'Enedis : ingestion, stockage, transformation, tests de qualité, supervision, puis passage sur le cloud. Chaque brique est réalisée sous forme d'un kata court, mesuré et documenté, avec ses choix d'architecture justifiés dans des ADR.

## État d'avancement

| Brique | Contenu | État |
| --- | --- | --- |
| **Kata 1 — Ingestion** | Job Python idempotent (API Enedis → Parquet), image Docker optimisée en 7 étapes, exploration du bronze | Terminé |
| **Kata 2 — Plateforme en une commande** | Stack docker compose : Postgres, ingestion, chargement, dbt, Prometheus et Grafana | En cours (étapes 0 et 1 sur 5) |
| Kata 3 — CI/CD | GitHub Actions : tests, build, scan des vulnérabilités, publication des images | À venir |
| Cloud | Bronze sur S3, infrastructure en Terraform, Glue et Athena | À venir |

## Architecture cible du kata 2

```text
                 JOBS BATCH (démarrent, travaillent, s'arrêtent)

  API Enedis ──▶ [ ingest ] ──▶ volume « bronze » (Parquet)                    ✅ étape 1
                     │ réussite
                     ▼
                 [ load ] ──▶ Postgres, schéma raw (historique des versions)   étape 2
                     │ réussite
                     ▼
                 [ dbt ] ──▶ Postgres, couche silver + tests de qualité        étape 3

                 SERVICES PERMANENTS (tournent en continu, avec healthcheck)

  [ postgres ] ◀── [ postgres-exporter ] ◀── [ prometheus ] ◀── [ grafana ]
   ✅ étape 0                         étape 4
```

Principes retenus :

- **Un service par responsabilité** : l'ingestion ne connaît pas Postgres, le chargement ne connaît pas l'API, dbt ne lit que Postgres. Chaque brique se teste et se relance seule.
- **Le bronze reste en Parquet**, dans un volume nommé partagé ; Postgres en reçoit une copie brute qui garde l'historique des versions.
- **Les jobs s'enchaînent sur leurs codes de sortie** (`service_completed_successfully`), et attendent que Postgres soit réellement prêt (`service_healthy`).
- **Aucun secret dans le dépôt** : identifiants dans un fichier `.env` local, jamais versionné.

## Démarrage rapide

Prérequis : Docker Desktop et Git.

```bash
git clone <url-du-dépôt> && cd enedis-data-platform
cp .env.example .env               # puis choisis un mot de passe dans .env

docker compose up -d postgres      # base de données, en arrière-plan
docker compose ps                  # attendre « healthy »

docker compose run --rm ingest     # récupère les données Enedis dans le volume bronze
```

Relancer `ingest` ne télécharge rien de nouveau tant qu'Enedis n'a pas publié de nouvelle version.

### Configuration (`.env`)

| Variable | Rôle | Exemple |
| --- | --- | --- |
| `POSTGRES_DB` | Nom de la base | `enedis` |
| `POSTGRES_USER` | Utilisateur | `enedis` |
| `POSTGRES_PASSWORD` | Mot de passe (à choisir) | — |
| `POSTGRES_HOST_PORT` | Port publié sur la machine hôte | `15432` |
| `DATASET_ID` | Jeu de données Enedis à ingérer | `consommation-electrique-par-secteur-dactivite-region` |

Depuis la machine hôte (client SQL, notebook), Postgres est joignable sur `localhost:${POSTGRES_HOST_PORT}`. Entre conteneurs, il l'est sur `postgres:5432`.

## Structure du dépôt

```text
enedis-data-platform/
├── compose.yaml              # la stack (postgres, ingest ; load, dbt et supervision à venir)
├── .env.example              # variables à recopier dans .env
├── ingestion/                # kata 1 : job d'ingestion, Dockerfile, tests, notebook d'exploration
│   ├── README.md
│   └── docs/                 # journal du kata 1 et ADR 0001
└── docs/
    └── kata-compose.md       # journal du kata 2
```

## Documentation

- [`ingestion/README.md`](ingestion/README.md) : le job d'ingestion, ses résultats et l'exploration du bronze.
- [`ingestion/docs/kata-dockerfile.md`](ingestion/docs/kata-dockerfile.md) : journal du kata 1, de 1 740 Mo à 449 Mo.
- [`ingestion/docs/adr/0001-image-docker-ingestion.md`](ingestion/docs/adr/0001-image-docker-ingestion.md) : choix de l'image Docker.
- [`docs/kata-compose.md`](docs/kata-compose.md) : journal du kata 2, en cours.






Voici le dossier complet du composant : load.zip. Il contient le script, ses tests, le Dockerfile (même modèle que celui de l'ingestion), les dépendances épinglées et un .dockerignore.

J'ai testé le script avec les versions de ton kata 1 (pandas 2.2.3 et pyarrow 23.0.1) sur un Postgres et un jeu factice : les tests unitaires passent, le premier lancement charge toutes les lignes, le second répond « déjà chargée », et une base inaccessible ou un bronze vide renvoient le code de sortie 1. Je n'ai en revanche pas pu construire l'image Docker de mon côté : c'est ton build qui la validera.


- 1. Ajout du service load dasn le compose.yaml (sous ingest)

  load:
    build:
      context: ./load
      args:
        VERSION: ${VERSION:-dev}
        GIT_SHA: ${GIT_SHA:-unknown}
    image: enedis-load:${VERSION:-dev}
    environment:
      DATASET_ID: ${DATASET_ID}
      DATABASE_URL: postgresql+psycopg://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}
    volumes:
      - bronze:/data:ro
    depends_on:
      postgres:
        condition: service_healthy

Cette section en fin de script yaml ne liste pas les services qui utilisent un volume. Elle déclare les volumes nommés qui existent dans le projet, et chacun n'y figure qu'une seule fois :

yaml
volumes:
  pgdata:
  bronze:

bronze y est déjà, puisque tu l'as déclaré pour ingest. Avec - bronze:/data:ro, load ne crée pas de nouveau volume. Il monte le même volume qu'ingest, ce qui fait passer les données d'un service à l'autre :

ingest  ──écrit──►  [volume bronze]  ──lit (:ro)──►  load

Si tu ajoutais une deuxième ligne bronze: en bas, tu aurais une clé en double et le YAML serait invalide.

Tu n'ajouterais une entrée que pour un nouveau volume, par exemple - cache:/cache dans un service. Si tu l'oubliais, compose refuserait de démarrer avec une erreur du type service "load" refers to undefined volume cache.

Pour vérifier :

bash
docker compose config --volumes

bronze
pgdata

verification indentation etc..

bash
docker compose config

- 2. Construis l'image : les tests tournent pendant le build, comme au kata 1.

bash
GIT_SHA=$(git rev-parse --short HEAD) docker compose build load

- 3. Lance le chargement deux fois
docker compose run --rm load      # 1er lancement : 9 168 lignes chargées
docker compose run --rm load      # 2e lancement : « déjà chargée »

docker compose run --rm load
[+]  1/1t 1/11
 ✔ Container enedis-postgres-1 Running                                                                                                                                             0.0s
Container enedis-postgres-1 Waiting 
Container enedis-postgres-1 Healthy 
Container enedis-load-run-d141e66b7dae Creating 
Container enedis-load-run-d141e66b7dae Created 
INFO:load:Partition version=2026-10-13T12-26-40.858Z : 9168 lignes, version 2026-10-13T12:26:40.858Z
INFO:load:9168 lignes chargées dans raw.consommation_region

- 4. Verification dasn la base
docker compose exec postgres psql -U enedis -d enedis \
  -c "select _version, count(*) from raw.consommation_region group by 1;"

        _version         | count 
--------------------------+-------
 2026-10-13T12:26:40.858Z |  9168
(1 row)

Et la requête doit toujours renvoyer 9 168 lignes, pas 18 336.

Une correction de ma part : je t'avais annoncé un avertissement sur les noms tronqués, et tu n'en as pas eu. C'est normal : Postgres envoie un simple NOTICE, que psycopg ne fait pas remonter dans les logs. La troncature a donc eu lieu sans aucun message, ce qui la rend encore plus piégeuse. Pour la voir :

docker compose exec postgres psql -U enedis -d enedis -c "
select column_name, length(column_name)
from information_schema.columns
where table_schema = 'raw' and table_name = 'consommation_region'
  and length(column_name) = 63;"

  select column_name, length(column_name)
from information_schema.columns
where table_schema = 'raw' and table_name = 'consommation_region'
  and length(column_name) = 63;"
                           column_name                           | length 
-----------------------------------------------------------------+--------
 conso_totale_corrigee_de_l_alea_climatique_usages_thermosensibl |     63
 conso_moyenne_corrigee_de_l_alea_climatique_usages_thermosensib |     63

 Dernier test : que se passe-t-il si la base est arrêtée ?

 docker compose stop postgres
docker compose run --rm --no-deps load; echo "code de sortie : $?"
docker compose start postgres

--no-deps est indispensable ici. Sans cette option, run redémarrerait Postgres tout seul à cause du depends_on, et le test ne prouverait rien. Tu dois obtenir une trace d'erreur de connexion, puis code de sortie : 1. Un orchestrateur saura ainsi que le job a échoué.

code de sortie : 1

Les deux tests sont bons. Il y a cependant deux colonnes tronquées, pas une comme je te l'avais annoncé. J'ai vérifié le modèle dbt que j'ai préparé pour l'étape 3 : il renomme bien la première (conso_totale_..._thermosensibl), mais il ignore la seconde, conso_moyenne_..._thermosensib. Je la corrigerai dans le staging avant de te l'envoyer. Ce sera un bon point à noter dans le constat 18 : il faut lister toutes les colonnes de 63 caractères, pas seulement celle qu'on a repérée.

Pourquoi .DS_Store apparaît

Il est marqué modified, pas untracked. Ça veut dire qu'il est déjà suivi par git : il a été commité avant que tu l'ajoutes au .gitignore. Or le .gitignore ne s'applique qu'aux fichiers que git ne suit pas encore. Une fois un fichier commité, git continue à surveiller ses modifications, et macOS le réécrit dès que tu ouvres le dossier dans le Finder.

La solution consiste à le retirer de l'index sans le supprimer de ton disque :

git ls-files | grep DS_Store          # liste tous ceux qui sont suivis
git rm --cached .DS_Store             # répète pour chaque chemin listé

Si la liste en contient plusieurs, tu peux tous les retirer d'un coup :
git ls-files -z | grep -z DS_Store | xargs -0 git rm --cached