# Kata Docker n°2 — La plateforme en une commande

Journal pour refaire le kata : faire travailler plusieurs conteneurs ensemble avec docker compose, jusqu'à lancer toute la plateforme (ingestion, chargement, transformation, supervision) en une seule commande. Chaque étape correspond à un tag Git (`k2-etape-0`, `k2-etape-1`…).

État : étapes 0 et 1 terminées, étapes 2 à 5 à venir.

## Sommaire

- [Organisation du travail](#organisation-du-travail)
- [Commandes utiles](#commandes-utiles)
- [Étape 0 — Postgres : volume, secrets et healthcheck](#étape-0--postgres--volume-secrets-et-healthcheck)
- [Étape 1 — Le job d'ingestion dans compose](#étape-1--le-job-dingestion-dans-compose)
- [Étapes suivantes](#étapes-suivantes)
- [Pièges rencontrés](#pièges-rencontrés)

## Organisation du travail

Tout se pilote **depuis la racine du dépôt**, où se trouve `compose.yaml`. On ne va dans un sous-dossier que pour lancer les tests unitaires d'un composant (`cd ingestion && pytest -q`, avec son venv).

Deux familles d'images cohabitent dans la stack :

- **les images construites** à partir du code du projet (`build: ./ingestion`) : `ingest`, puis `load` ;
- **les images téléchargées toutes prêtes** (`image: …`) : Postgres, puis dbt, Prometheus, Grafana et l'exporter. Elles viennent de différents registres : Docker Hub (images officielles comme `postgres`, ou d'éditeurs vérifiés comme `grafana/grafana`), GHCR pour dbt, Quay pour l'exporter.

Dans tous les cas, on **épingle une version précise**, jamais `latest`.

## Commandes utiles

```bash
docker compose config                 # le fichier tel que compose l'a compris (variables remplacées)
docker compose up -d <service>        # démarre un service permanent en arrière-plan
docker compose run --rm <service>     # lance un job ponctuel, puis supprime son conteneur
docker compose ps -a                  # état de tous les conteneurs, y compris les jobs terminés
docker compose logs -f <service>      # suit les logs d'un service
docker compose down                   # supprime les conteneurs, CONSERVE les volumes
docker compose down -v                # supprime les conteneurs ET les volumes (perte des données)

# Inspecter un volume nommé depuis un conteneur jetable
docker run --rm -v enedis_bronze:/data alpine find /data -name "*.parquet"
```

## Étape 0 — Postgres : volume, secrets et healthcheck

**But :** un Postgres dont les identifiants sont hors du code, qui conserve ses données entre deux redémarrages et signale quand il est prêt.

**Fichiers :**

- `.gitignore` à la racine, avec `.env` et `.DS_Store` (celui d'`ingestion/` ne protège que ce dossier) ;
- `.env.example`, versionné, avec des valeurs fictives ; `.env`, sa copie locale avec le vrai mot de passe, jamais versionnée ;
- `compose.yaml` :

```yaml
name: enedis

services:
  postgres:
    image: postgres:17
    environment:
      POSTGRES_DB: ${POSTGRES_DB}
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
    ports:
      - "${POSTGRES_HOST_PORT:-15432}:5432"   # port de l'hôte : port du conteneur
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 5s
      timeout: 3s
      retries: 10
      start_period: 10s

volumes:
  pgdata:
```

**Vérifications :**

```bash
docker compose up -d postgres
docker compose ps                     # « starting », puis « healthy »

# Persistance : la table survit à « down », pas à « down -v »
docker compose exec postgres psql -U enedis -d enedis -c "create table test(id int); insert into test values (1);"
docker compose down && docker compose up -d postgres
docker compose exec postgres psql -U enedis -d enedis -c "select * from test;"   # 1 ligne
docker compose down -v && docker compose up -d postgres
docker compose exec postgres psql -U enedis -d enedis -c "select * from test;"   # relation "test" does not exist
```

**À retenir :**

- **« Conteneur démarré » ne veut pas dire « service prêt ».** Postgres met quelques secondes à accepter des connexions, plus encore sur un volume neuf qu'il doit initialiser. C'est ce que vérifie le healthcheck (`pg_isready`), et c'est sur lui que s'appuieront les jobs suivants.
- **`$$` dans le healthcheck** : un `$` simple serait remplacé par compose à la lecture du fichier ; `$$` transmet un `$` littéral au shell du conteneur.
- **`${VARIABLE:-valeur}`** (le symbole est `:-`) : valeur par défaut si la variable n'est pas définie dans `.env`.
- **Le port publié dépend de la machine, pas du projet** : il est donc configurable dans `.env`. Entre conteneurs, le port reste 5432.
- **`down` conserve les volumes, `down -v` les détruit.** Sur une vraie base, `-v` est une perte de données.
- **`postgres:17` plutôt que 18** : l'image 18 range ses données ailleurs, et le montage `/var/lib/postgresql/data` ne correspond plus.
- **Limite des secrets dans `.env`** : ils deviennent des variables d'environnement, visibles avec `docker inspect`. La rubrique `secrets:` de compose les monte comme des fichiers, à envisager pour l'ADR 0002.

## Étape 1 — Le job d'ingestion dans compose

**But :** le job du kata 1 devient un service de la stack, qui écrit le bronze dans un volume nommé.

**Ajout à `compose.yaml`** (une ligne vide entre deux services pour la lisibilité) :

```yaml
  ingest:
    build:
      context: ./ingestion
      args:
        VERSION: ${VERSION:-dev}
        GIT_SHA: ${GIT_SHA:-unknown}
    image: enedis-ingest:${VERSION:-dev}
    environment:
      DATASET_ID: ${DATASET_ID}
    volumes:
      - bronze:/data

volumes:
  pgdata:
  bronze:
```

**Vérifications :**

```bash
docker compose config --quiet && echo "compose.yaml valide"
GIT_SHA=$(git rev-parse --short HEAD) docker compose build ingest

docker compose run --rm ingest        # 1er lancement : 9 168 lignes écrites
docker compose run --rm ingest        # 2e lancement : « Version … déjà ingérée »

docker run --rm -v enedis_bronze:/data alpine find /data -name "*.parquet"
docker run --rm -v enedis_bronze:/data alpine ls -ln /data    # propriétaire 1000:1000
```

**À retenir :**

- **`run` pour un job, `up` pour un service.** `run --rm` lance une exécution ponctuelle et supprime le conteneur ensuite ; `up -d` démarre un service durable.
- **Un volume nommé vit dans la machine virtuelle Linux de Docker Desktop**, pas dans un dossier du Mac. On l'inspecte en le montant dans un conteneur jetable, ici `alpine`, une image Linux de quelques Mo (`latest` est acceptable pour un outil jetable, pas pour les images de la plateforme).
- **Le volume nommé règle le problème d'UID du kata 1** : Docker l'initialise avec les droits du dossier `/data` de l'image, qui appartient à l'utilisateur `app` (UID 1000). Ça fonctionne à l'identique sur un serveur Linux.
- **Le revers** : le notebook d'exploration ne voit pas ce volume ; il continue d'utiliser le `data/` local du kata 1.
- **Le job reste idempotent** dans ce nouvel environnement.

## Étapes suivantes

| Étape | Contenu |
| --- | --- |
| 2 | Service `load` : chargement idempotent du bronze dans le schéma `raw` de Postgres, `depends_on` avec `service_healthy` |
| 3 | dbt : couche silver et tests de qualité issus des constats de l'exploration |
| 4 | Observabilité : postgres-exporter, Prometheus et Grafana configurés par fichiers |
| 5 | Une seule commande : enchaînement des jobs, Makefile, test depuis un clone neuf, ADR 0002 |

## Pièges rencontrés

| Symptôme | Cause | Solution |
| --- | --- | --- |
| `bind: address already in use` sur 5432, puis sur 5433 | Deux Postgres installés localement sur le Mac, démarrés comme services système | Port publié configurable (`POSTGRES_HOST_PORT=15432`) ; ménage des installations locales à faire plus tard |
| `lsof` n'affiche aucun occupant | Sans `sudo`, `lsof` ne voit que ses propres processus | `sudo lsof -nP -iTCP -sTCP:LISTEN \| grep postgres` |
| L'occupant n'apparaît pas dans `docker ps` | Ce n'est pas un conteneur, mais un programme installé sur macOS | Le chercher avec `lsof`, pas avec Docker |
| `healthcheck` rattaché au mauvais service | Bloc `ingest` inséré entre les propriétés de `postgres` ; le fichier reste valide, donc aucune erreur | Ligne vide entre services ; extension YAML de Red Hat dans VS Code ; relire `docker compose config` |
| Erreur 404 de l'API sur `…/datasets/IDD` | Mauvaise valeur de `DATASET_ID` transmise au conteneur | Vérifier `.env` et `echo $DATASET_ID` : une variable du terminal est prioritaire sur `.env` ; contrôler avec `docker compose config \| grep DATASET_ID` |
| `psql: … No such file or directory` juste après un `up` | Postgres pas encore prêt, surtout sur un volume neuf à initialiser | Attendre l'état `healthy` |