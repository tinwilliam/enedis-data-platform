# Kata Docker n°2 — La plateforme en une commande

Journal pour refaire le kata : faire travailler plusieurs conteneurs ensemble avec docker compose, jusqu'à lancer toute la plateforme (ingestion, chargement, transformation, supervision) en une seule commande. Chaque étape correspond à un tag Git (`k2-etape-0`, `k2-etape-1`…).

État : étapes 0 à 2 terminées, étapes 3 à 5 à venir.

## Sommaire

- [Organisation du travail](#organisation-du-travail)
- [Commandes utiles](#commandes-utiles)
- [Étape 0 — Postgres : volume, secrets et healthcheck](#étape-0--postgres--volume-secrets-et-healthcheck)
- [Étape 1 — Le job d'ingestion dans compose](#étape-1--le-job-dingestion-dans-compose)
- [Étape 2 — Le chargement du bronze dans Postgres](#étape-2--le-chargement-du-bronze-dans-postgres)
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
docker compose run --rm --no-deps <service>   # idem, sans démarrer les dépendances (tests de panne)
docker compose config --volumes       # liste les volumes nommés déclarés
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

## Étape 2 — Le chargement du bronze dans Postgres

**But :** un job `load` qui copie la dernière partition du bronze dans le schéma `raw` de Postgres, sans jamais créer de doublon, et qui échoue proprement si la base n'est pas joignable.

**Fichiers :** un nouveau dossier `load/`, construit sur le même modèle que `ingestion/` :

```text
load/
├── Dockerfile            # 3 étapes deps / test / runtime, base figée par digest, utilisateur non-root
├── .dockerignore
├── requirements.txt      # pandas 2.2.3, pyarrow 23.0.1, SQLAlchemy 2.1.10, psycopg[binary] 3.3.10
├── requirements-dev.txt  # + pytest
├── pytest.ini
├── src/load.py
└── tests/test_load.py
```

Fonctionnement de `load.py` :

1. il prend la partition la plus récente du bronze (`version=*/data.parquet`, triées par nom) ;
2. dans **une seule transaction**, il crée le schéma `raw` s'il n'existe pas, puis vérifie si cette version y est déjà ;
3. si oui, il s'arrête (« déjà chargée ») ; sinon, il ajoute les lignes et recompte : si le compte ne correspond pas, il lève une erreur et la transaction est annulée ;
4. toute erreur donne le code de sortie 1.

La table `raw.consommation_region` garde **toutes les versions** chargées, distinguées par la colonne `_version` : c'est l'historique, et dbt ne lira que la dernière.

**Ajout à `compose.yaml`** (sous `ingest`) :

```yaml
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
```

La section `volumes:` en bas du fichier ne change pas : `bronze` y est déjà déclaré.

**Vérifications :**

```bash
docker compose config --volumes                     # bronze, pgdata
GIT_SHA=$(git rev-parse --short HEAD) docker compose build load

docker compose run --rm load      # 1er lancement : 9168 lignes chargées dans raw.consommation_region
docker compose run --rm load      # 2e lancement : « Version … déjà chargée (9168 lignes) : rien à faire »

docker compose exec postgres psql -U enedis -d enedis \
  -c "select _version, count(*) from raw.consommation_region group by 1;"
#  2026-10-13T12:26:40.858Z | 9168      (toujours 9168 après le 2e lancement, pas 18336)

# Colonnes tronquées par Postgres
docker compose exec postgres psql -U enedis -d enedis -c "
select column_name, length(column_name)
from information_schema.columns
where table_schema = 'raw' and table_name = 'consommation_region'
  and length(column_name) = 63;"

# Panne : base arrêtée
docker compose stop postgres
docker compose run --rm --no-deps load; echo "code de sortie : $?"   # code de sortie : 1
docker compose start postgres
```

Résultats obtenus :

| Vérification | Attendu | Obtenu |
| --- | --- | --- |
| Build (tests unitaires pendant le build) | 2 tests OK | OK |
| 1er chargement | 9 168 lignes | 9 168 lignes |
| 2e chargement | « déjà chargée », aucun doublon | OK, toujours 9 168 lignes |
| Colonnes de 63 caractères | au moins une | **deux** (voir ci-dessous) |
| Base arrêtée | code de sortie 1 | 1 |

**Constat 18 — la troncature silencieuse des noms de colonnes :** Postgres limite les identifiants à 63 caractères et coupe les noms plus longs **sans erreur**. Il envoie seulement un `NOTICE`, que psycopg ne fait pas remonter dans les logs. Deux colonnes Enedis sont touchées :

| Nom d'origine | Nom dans Postgres |
| --- | --- |
| `conso_totale_corrigee_de_l_alea_climatique_usages_thermosensibles_mwh` | `conso_totale_corrigee_de_l_alea_climatique_usages_thermosensibl` |
| `conso_moyenne_corrigee_de_l_alea_climatique_usages_thermosensibles_mwh` | `conso_moyenne_corrigee_de_l_alea_climatique_usages_thermosensib` |

Le staging dbt (étape 3) devra renommer **les deux**. La leçon : chercher toutes les colonnes de 63 caractères par requête, plutôt que se fier à celle qu'on a repérée à l'œil.

**À retenir :**

- **Un volume partagé relie deux jobs** : `ingest` écrit dans `bronze`, `load` le lit. Le volume n'est déclaré qu'une fois en bas du fichier ; chaque service ne fait que le monter.
- **`:ro` (lecture seule)** : `load` n'a aucune raison de modifier le bronze, donc il ne le peut pas. C'est le principe du moindre privilège appliqué aux fichiers.
- **Entre conteneurs, on vise le nom du service** : `postgres:5432`, pas `localhost:15432`. Le port publié ne sert qu'à la machine hôte.
- **`depends_on` + `service_healthy`** : `run` démarre Postgres tout seul s'il est arrêté, et attend qu'il soit prêt avant de lancer `load`.
- **`--no-deps`** désactive ce comportement : indispensable pour tester une panne, sinon compose « répare » la situation avant le test.
- **Idempotence par version** : on ne recharge pas une version déjà présente, et la vérification se fait dans la même transaction que l'écriture. Un chargement à moitié fait est annulé en entier.
- **Le code de sortie est le contrat avec l'orchestrateur** : 0 = succès, 1 = échec. C'est sur lui que reposera l'enchaînement `ingest → load → dbt` de l'étape 5.

## Étapes suivantes

| Étape | Contenu |
| --- | --- |
| 3 | dbt : couche silver et tests de qualité issus des constats de l'exploration (dont le renommage des deux colonnes tronquées) |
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
| Pas d'avertissement sur les noms de colonnes trop longs | Postgres tronque à 63 caractères et envoie un simple `NOTICE`, que psycopg n'affiche pas | Requête sur `information_schema.columns` avec `length(column_name) = 63` |
| `.DS_Store` apparaît en *modified* malgré le `.gitignore` | Il avait été commité avant d'être ignoré ; le `.gitignore` ne concerne que les fichiers non suivis | `git rm --cached .DS_Store` (déjà indexé, pas besoin de `git add`), commit séparé, contrôle avec `git check-ignore -v .DS_Store` |