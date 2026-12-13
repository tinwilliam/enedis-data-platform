# Kata Docker n°2 — La plateforme en une commande

Journal pour refaire le kata : faire travailler plusieurs conteneurs ensemble avec docker compose, jusqu'à lancer toute la plateforme (ingestion, chargement, transformation, supervision) en une seule commande. Chaque étape correspond à un tag Git (`k2-etape-0`, `k2-etape-1`…).

État : **terminé** (étapes 0 à 5, plus le bonus 3b).

## Sommaire

- [Organisation du travail](#organisation-du-travail)
- [Commandes utiles](#commandes-utiles)
- [Étape 0 — Postgres : volume, secrets et healthcheck](#étape-0--postgres--volume-secrets-et-healthcheck)
- [Étape 1 — Le job d'ingestion dans compose](#étape-1--le-job-dingestion-dans-compose)
- [Étape 2 — Le chargement du bronze dans Postgres](#étape-2--le-chargement-du-bronze-dans-postgres)
- [Étape 3 — dbt : couche silver et tests de qualité](#étape-3--dbt--couche-silver-et-tests-de-qualité)
- [Étape 3b — Modélisation dimensionnelle : le schéma en étoile](#étape-3b--modélisation-dimensionnelle--le-schéma-en-étoile)
- [Étape 4 — Observabilité : Prometheus et Grafana](#étape-4--observabilité--prometheus-et-grafana)
- [Étape 5 — Une seule commande : Makefile, clone neuf, ADR 0002](#étape-5--une-seule-commande--makefile-clone-neuf-adr-0002)
- [Explorer la plateforme](#explorer-la-plateforme)
- [Bilan du kata 2](#bilan-du-kata-2)
- [Pièges rencontrés](#pièges-rencontrés)

## Organisation du travail

Tout se pilote **depuis la racine du dépôt**, où se trouve `compose.yaml`. On ne va dans un sous-dossier que pour lancer les tests unitaires d'un composant (`cd ingestion && pytest -q`, avec son venv).

Deux familles d'images cohabitent dans la stack :

- **les images construites** à partir du code du projet (`build: ./ingestion`) : `ingest`, `load` et `dbt` ;
- **les images téléchargées toutes prêtes** (`image: …`) : Postgres, postgres-exporter, Prometheus et Grafana. Elles viennent de différents registres : Docker Hub (images officielles comme `postgres`, ou d'éditeurs comme `prom/prometheus` et `grafana/grafana`), Quay pour l'exporter.

Dans tous les cas, on **épingle une version précise**, jamais `latest`.

## Commandes utiles

```bash
docker compose config                 # le fichier tel que compose l'a compris (variables remplacées)
docker compose up -d <service>        # démarre un service permanent en arrière-plan
docker compose run --rm <service>     # lance un job ponctuel, puis supprime son conteneur
docker compose run --rm --no-deps <service>   # idem, sans démarrer les dépendances (tests de panne)
docker compose config --volumes       # liste les volumes nommés déclarés
docker compose build --progress=plain <service>   # build avec la sortie complète de chaque RUN (indispensable pour déboguer)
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

## Étape 3 — dbt : couche silver et tests de qualité

**But :** transformer `raw` en une couche silver propre, et traduire en tests automatiques les constats de l'exploration. Le notebook disait « voici ce qu'on a vu » ; dbt vérifie désormais à chaque exécution que c'est toujours vrai.

**Fichiers :** un nouveau dossier `transform/`, le projet dbt :

```text
transform/
├── Dockerfile              # image dbt du projet (voir plus bas)
├── .dockerignore
├── requirements.txt        # dbt-core 1.12.8, dbt-postgres 1.11.0
├── dbt_project.yml         # variables nb_regions = 12, annee_rupture = 2018
├── profiles.yml            # connexion via variables d'environnement : aucun secret, donc versionné
├── packages.yml            # dbt_utils 1.4.2, version exacte
├── macros/generate_schema_name.sql   # schémas « staging » et « marts » sans préfixe
├── models/
│   ├── staging/            # _sources.yml + stg_enedis__consommation_region (vue)
│   └── marts/              # fct_consommation, dim_region, fct_thermosensibilite_residentielle (tables) + _marts.yml
└── tests/                  # 5 tests singuliers, un par constat
```

Les deux couches :

| Couche | Schéma | Matérialisation | Rôle |
| --- | --- | --- | --- |
| Staging | `staging` | vue | dernière version de `raw` seulement, colonnes typées et renommées, colonnes techniques Data Fair écartées |
| Marts | `marts` | tables | `fct_consommation` (grain : année × région × catégorie × grand secteur × NAF), `dim_region`, `fct_thermosensibilite_residentielle` (résidentiel seulement) |

Le staging renomme les **deux colonnes tronquées** par Postgres (constat 18, découvert à l'étape 2).

Les tests, chacun relié à un constat du notebook :

| Test | Type | Constat |
| --- | --- | --- |
| clé unique (année, région, catégorie, grand secteur, NAF) | générique (`dbt_utils`) | 7 |
| `not_null`, `accepted_values` sur la catégorie, relation vers `dim_region` | génériques | 1, 7 |
| une ligne par région et par année dans la thermosensibilité | générique (`dbt_utils`) | 5 |
| `assert_annee_dans_les_bornes` | singulier | 1 |
| `assert_conso_moyenne_coherente` (total = sites × moyenne, à 1 %) | singulier | 8 |
| `assert_regions_chaque_annee` (12 régions chaque année) | singulier | 11 |
| `assert_petit_professionnel_avant_rupture` (rien après 2018) | singulier | 12 |
| `assert_valeurs_positives` | singulier | 14 |

**L'image dbt est construite par le projet.** Les images officielles de dbt Labs sur GHCR s'arrêtent à la version 1.9, trop ancienne pour la syntaxe `arguments:` des tests génériques. Le Dockerfile reprend donc le modèle des autres images : base Python figée par digest, versions épinglées, utilisateur non-root, et `dbt deps` lancé **pendant le build**, pour que l'exécution n'ait pas besoin d'Internet.

**Ajout à `compose.yaml`** (sous `load`) :

```yaml
  dbt:
    build:
      context: ./transform
      args:
        VERSION: ${VERSION:-dev}
        GIT_SHA: ${GIT_SHA:-unknown}
    image: enedis-transform:${VERSION:-dev}
    environment:
      POSTGRES_HOST: postgres
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    depends_on:
      postgres:
        condition: service_healthy
      load:
        condition: service_completed_successfully
```

Et dans `.gitignore` : `transform/target/`, `transform/logs/`, `transform/dbt_packages/` (utiles si dbt tourne hors de Docker).

**Vérifications :**

```bash
GIT_SHA=$(git rev-parse --short HEAD) docker compose build --progress=plain dbt

docker compose run --rm dbt; echo "code de sortie : $?"
#  Done. PASS=20 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=20
#  code de sortie : 0

# Les tables de la couche silver (remplacer enedis par l'utilisateur et la base choisis dans .env)
docker compose exec postgres psql -U enedis -d enedis -c "\dt marts.*"
#  dim_region, fct_consommation, fct_thermosensibilite_residentielle

# Casser un constat volontairement, sans reconstruire l'image
docker compose run --rm dbt build --vars '{nb_regions: 11}'; echo "code de sortie : $?"
#  FAIL sur assert_regions_chaque_annee, code de sortie : 1
```

Sur les vraies données Enedis : **20 tests sur 20 réussis** (3 tables, 1 vue, 16 tests), en moins d'une seconde. Le premier build a pris environ 6 minutes, presque entièrement pour installer dbt ; les builds suivants réutilisent cette couche.

**À retenir :**

- **`service_completed_successfully`** : `run dbt` relance d'abord `load` (« déjà chargée »), et ne démarre dbt que si `load` s'est terminé avec le code 0. Les codes de sortie pilotent la chaîne.
- **`dbt build`** enchaîne modèles et tests dans l'ordre des dépendances : si un test échoue sur un modèle, les modèles qui en dépendent ne sont pas construits. Une donnée fausse ne se propage pas.
- **Un test qui n'a jamais échoué ne prouve rien** : d'où le test volontairement cassé avec `--vars`, qui change une variable pour une seule exécution.
- **La silver ne lit que la dernière version, `raw` les garde toutes** : on peut reconstruire la silver d'une version passée en changeant une ligne du staging.
- **Chaque test cite son constat** : le lien entre exploration et production est explicite.
- **Image construite plutôt que téléchargée** quand l'image officielle n'est plus maintenue : on garde la main sur les versions, au prix d'un premier build plus long.
- **`--progress=plain`** affiche la sortie de chaque `RUN` : sans lui, BuildKit peut masquer le message d'erreur.

## Étape 3b — Modélisation dimensionnelle : le schéma en étoile

**But :** clarifier les couches de l'architecture médaillon et transformer les marts en un vrai modèle en étoile, prêt pour l'usage métier.

**Le constat de départ :** à l'étape 3, tout le projet dbt était appelé « silver ». En réalité, le staging fait le travail de la silver (nettoyer, typer, garder la dernière version), et les marts (`fct_`, `dim_`) relèvent de la **gold**, comme dans la convention Databricks. Et l'étoile n'était qu'amorcée : une seule dimension, l'année, la catégorie et le secteur restant écrits en clair dans les faits.

**Les couches après cette étape :**

| Couche | Où | Contenu |
| --- | --- | --- |
| Bronze | volume `bronze` (Parquet), puis `raw.consommation_region` | copie fidèle de l'API, toutes les versions |
| Silver | schéma `silver` | `stg_enedis__consommation_region` (vue) + le seed `categories_consommation` |
| Gold | schéma `gold` | le modèle en étoile et un agrégat (tables) |

Les schémas Postgres portent maintenant le nom des couches (`+schema: silver` / `+schema: gold` dans `dbt_project.yml`). Les dossiers dbt gardent leurs noms usuels, `staging/` et `marts/`.

**Le modèle en étoile :**

```text
                         dim_categorie
                   (code + libellé, via un seed)
                               │
   dim_annee ───────── fct_consommation ───────── dim_region
   (indicateur avant/après     │                  (code, nom)
    ventilation 2018)          │
                          dim_secteur
                  (secteur_id → grand secteur + code NAF)

   fct_thermosensibilite_residentielle ── partage dim_annee et dim_region
   agg_conso_region_annee              ── agrégat prêt pour un tableau de bord
```

**Fichiers ajoutés ou modifiés dans `transform/` :**

| Fichier | Rôle |
| --- | --- |
| `seeds/categories_consommation.csv` | libellés RES / PRO / ENT, absents des données Enedis |
| `models/marts/dim_annee.sql` | une ligne par année, avec `est_avant_ventilation_secteurs` (constat 12) |
| `models/marts/dim_categorie.sql` | lit le seed |
| `models/marts/dim_secteur.sql` | grand secteur + code NAF, clé de substitution `secteur_id` |
| `models/marts/fct_consommation.sql` | réduite aux clés et aux mesures |
| `models/marts/agg_conso_region_annee.sql` | consommation par région et par année, moyenne recalculée |
| `models/marts/_marts.yml` | tests de l'étoile |
| `tests/assert_agregat_egal_aux_faits.sql` | l'agrégat retombe sur le total des faits, année par année |
| `tests/assert_*.sql` (5 tests de constats) | pointent désormais vers la silver |

**Les choix de modélisation :**

- **Grain de la table de faits** : une ligne par année × région × catégorie × secteur, vérifié par un test d'unicité.
- **Clé de substitution** pour le secteur : sa clé naturelle tient sur deux colonnes, dont le code NAF peut être vide. `dbt_utils.generate_surrogate_key` en fait un hachage unique et gère les valeurs vides.
- **Seed pour les libellés** : les données Enedis ne contiennent que des codes. Le référentiel est versionné dans le dépôt, et le test `relationships` remplace `accepted_values` : un code inconnu dans les faits fait échouer le build.
- **Mesures additives ou non** : `nb_sites` et `conso_totale_mwh` se somment ; `conso_moyenne_mwh` jamais. L'agrégat recalcule la moyenne par site comme total ÷ sites.
- **Dimensions conformes** : la thermosensibilité réutilise `dim_annee` et `dim_region`. Deux faits qui partagent leurs dimensions forment une petite constellation.
- **Chaque couche ses tests** : les constats de l'exploration sont vérifiés en silver, où toutes les colonnes d'origine existent ; la gold vérifie l'intégrité de l'étoile (clés uniques, chaque clé de fait présente dans sa dimension, agrégat égal aux faits).

**Vérifications :**

```bash
rm -rf transform && unzip ~/Downloads/transform.zip -d .
GIT_SHA=$(git rev-parse --short HEAD) docker compose build dbt
docker compose run --rm dbt; echo "code de sortie : $?"
docker compose exec postgres psql -U enedis -d enedis -c "\dt gold.*"

# Anciens schémas : dbt ne supprime jamais ce qu'il ne gère plus
docker compose exec postgres psql -U enedis -d enedis -c "drop schema staging cascade; drop schema marts cascade;"
```

Résultats sur les vraies données : **40 tests sur 40 réussis** (1 seed, 7 tables, 1 vue, 31 tests), code de sortie 0.

| Table | Lignes | Lecture |
| --- | --- | --- |
| `fct_consommation` | 9 168 | autant que dans `raw` : aucune ligne perdue ni dupliquée |
| `dim_annee` | 15 | 15 années publiées |
| `dim_region` | 12 | les 12 régions (constat 11) |
| `dim_secteur` | 98 | combinaisons grand secteur × code NAF |
| `dim_categorie` | 3 | RES, PRO, ENT |
| `fct_thermosensibilite_residentielle` | 108 | 12 régions × 9 années : la thermosensibilité ne couvre qu'une partie des années (constat 5) |
| `agg_conso_region_annee` | 180 | 15 années × 12 régions |

**À retenir :**

- **Bronze, silver, gold** : la bronze garde la donnée telle qu'elle est arrivée, la silver la rend propre et fiable, la gold la rend utile pour une question métier.
- **On choisit d'abord le grain**, puis les dimensions qui le décrivent, puis les mesures. Une mesure non additive se recalcule, elle ne se somme pas.
- **Un test `relationships` par clé étrangère** : c'est l'intégrité référentielle qu'une base analytique n'impose pas d'elle-même.
- **dbt ne supprime pas** les objets qu'il ne gère plus : après un renommage de schéma, le ménage est manuel.
- Le message « *Unable to do partial parsing because saved manifest not found* » est normal en conteneur : `run --rm` jette `target/` à chaque exécution, et dbt relit tout le projet (environ une seconde).

## Étape 4 — Observabilité : Prometheus et Grafana

**But :** superviser Postgres avec des métriques et un tableau de bord dont toute la configuration est versionnée. Personne ne clique dans Grafana pour créer une source de données : un `docker compose up` sur une autre machine recrée tout à l'identique.

**Les trois services :**

```text
[ postgres ] ◀── [ postgres-exporter ] ◀── [ prometheus ] ◀── [ grafana ]
                  traduit les stats       interroge toutes    affiche les
                  Postgres en métriques   les 15 s (pull)     tableaux de bord
```

| Service | Image | Port sur l'hôte |
| --- | --- | --- |
| postgres-exporter | `quay.io/prometheuscommunity/postgres-exporter:v0.20.1` | aucun : interne à la stack |
| Prometheus | `prom/prometheus:v3.16.0` | `${PROMETHEUS_HOST_PORT:-9090}` |
| Grafana | `grafana/grafana:13.3.1` | `${GRAFANA_HOST_PORT:-3000}` |

**Fichiers :** un nouveau dossier `observability/`, monté en lecture seule dans les conteneurs :

```text
observability/
├── prometheus.yml                               # cibles : Prometheus lui-même et l'exporter
└── grafana/
    ├── provisioning/datasources/prometheus.yml  # source Prometheus créée au démarrage, uid fixe
    ├── provisioning/dashboards/dashboards.yml   # charge les tableaux de bord dans le dossier « Enedis »
    └── dashboards/enedis-postgres.json          # le tableau de bord, versionné
```

Le tableau de bord « Enedis — Postgres » est écrit sur mesure plutôt qu'importé : les modèles de la communauté contiennent des variables de source à remplir à l'import, qui cassent le provisioning automatique. Il affiche :

| Panneau | Métrique |
| --- | --- |
| Postgres joignable (OK / ARRÊTÉ) | `pg_up` |
| Taille de la base | `pg_database_size_bytes` |
| Connexions ouvertes, connexions par état | `pg_stat_activity_count` |
| Démarré depuis | `pg_postmaster_start_time_seconds` |
| Transactions par seconde | `rate(pg_stat_database_xact_commit[…])` |
| Lignes par table de la couche gold | `pg_stat_user_tables_n_live_tup` |

Une liste déroulante « Base » se remplit avec les bases que remonte l'exporter : le tableau de bord ne dépend pas du nom choisi dans `.env`.

**Ajouts à `.env.example`** (valeurs fictives ; les vraies valeurs vont dans `.env`, jamais versionné) :

```bash
GRAFANA_ADMIN_PASSWORD=change-moi
PROMETHEUS_HOST_PORT=9090
GRAFANA_HOST_PORT=3000
```

**Ajout à `compose.yaml`** (sous `dbt`) :

```yaml
  postgres-exporter:
    image: quay.io/prometheuscommunity/postgres-exporter:v0.20.1
    environment:
      DATA_SOURCE_NAME: postgresql://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}?sslmode=disable
    depends_on:
      postgres:
        condition: service_healthy

  prometheus:
    image: prom/prometheus:v3.16.0
    volumes:
      - ./observability/prometheus.yml:/etc/prometheus/prometheus.yml:ro
      - prometheus-data:/prometheus
    ports:
      - "${PROMETHEUS_HOST_PORT:-9090}:9090"
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:9090/-/healthy"]
      interval: 10s
      timeout: 3s
      retries: 5

  grafana:
    image: grafana/grafana:13.3.1
    environment:
      GF_SECURITY_ADMIN_PASSWORD: ${GRAFANA_ADMIN_PASSWORD}
    volumes:
      - ./observability/grafana/provisioning:/etc/grafana/provisioning:ro
      - ./observability/grafana/dashboards:/var/lib/grafana/dashboards:ro
      - grafana-data:/var/lib/grafana
    ports:
      - "${GRAFANA_HOST_PORT:-3000}:3000"
    depends_on:
      prometheus:
        condition: service_healthy

volumes:
  pgdata:
  bronze:
  prometheus-data:
  grafana-data:
```

**Vérifications :**

```bash
docker compose config --quiet && echo "compose.yaml valide"
docker compose up -d postgres postgres-exporter prometheus grafana
docker compose ps

# Métriques de l'exporter (son port n'est pas publié : on passe par le conteneur Prometheus)
docker compose exec prometheus wget -qO- http://postgres-exporter:9187/metrics | grep n_live_tup | head

# Test de panne : seule la base s'arrête, la supervision reste allumée
docker compose stop postgres         # le voyant passe à ARRÊTÉ, pg_up à 0
docker compose start postgres        # retour à OK, pg_up à 1
```

| Vérification | Attendu | Obtenu |
| --- | --- | --- |
| http://localhost:9090/targets | `prometheus` et `postgres` « UP » | OK |
| Requête `pg_up` dans Prometheus | 1 | 1 |
| Grafana, dossier « Enedis » | tableau de bord présent sans aucun clic | OK |
| Métrique `n_live_tup` | les tables de `raw`, `silver` et `gold` | OK : 9 168 lignes dans `raw` et `fct_consommation`, 180 dans l'agrégat |
| Base arrêtée | voyant ARRÊTÉ, `pg_up` à 0, puis retour à OK | OK |

**À retenir :**

- **Prometheus tire, il ne reçoit pas** (modèle *pull*) : il interroge chaque cible toutes les 15 secondes. Ça convient aux services permanents, pas aux jobs batch, qui ne vivent qu'une minute.
- **L'exporter fait l'interprète** entre Postgres et Prometheus. Et c'est lui qui signale la panne : il continue de tourner et renvoie `pg_up 0`. Un service arrêté ne peut pas annoncer lui-même qu'il est arrêté.
- **Configuration en lecture seule, données dans des volumes** : la configuration vient de Git (`:ro`) ; l'historique des métriques et l'état de Grafana vivent dans `prometheus-data` et `grafana-data`.
- **Un port non publié n'est joignable qu'entre conteneurs** : l'exporter n'a pas besoin d'être visible depuis l'hôte, seul Prometheus lui parle.
- **Une supervision dont on n'a jamais vu l'alerte se déclencher n'est pas une supervision testée.**
- **Savoir expliquer chaque chiffre** : les connexions ouvertes passent de 3 à 1 après la panne (seul l'exporter se reconnecte tout seul), puis remontent quand le client SQL de VS Code se reconnecte.

## Étape 5 — Une seule commande : Makefile, clone neuf, ADR 0002

**But :** n'importe qui clone le dépôt, recopie `.env.example` en `.env`, tape une commande, et obtient toute la plateforme. C'est le test ultime de reproductibilité.

**1. La chaîne complète des jobs.** Dernier maillon ajouté dans `compose.yaml`, dans le service `load` :

```yaml
    depends_on:
      ingest:
        condition: service_completed_successfully
      postgres:
        condition: service_healthy
```

```text
postgres (healthy) ─┐
ingest (code 0) ────┴──▶ load (code 0) ──▶ dbt
```

`docker compose run --rm dbt` déclenche désormais toute la chaîne, qui s'arrête au premier échec.

**2. Le Makefile**, à la racine :

| Commande | Effet |
| --- | --- |
| `make` | tout : `build`, `up`, `pipeline`, `status` |
| `make build` | construit les images (tests unitaires compris), avec le commit courant dans les labels |
| `make up` | démarre la base et la supervision, et attend qu'elles soient prêtes (`--wait`) |
| `make pipeline` | lance `ingest → load → dbt` |
| `make status` | état des conteneurs et adresses des outils |
| `make docs` | documentation dbt et graphe de lignage sur http://localhost:8080 |
| `make logs` | suit les logs de tous les services |
| `make down` | arrête et supprime les conteneurs, **conserve** les données |
| `make clean` | supprime aussi les volumes, après confirmation |
| `make help` | liste les commandes |

Toutes les cibles vérifient d'abord que `.env` existe, avec un message clair sinon. `make status` remplace `0.0.0.0` par `localhost` dans les adresses : `0.0.0.0` veut dire « toutes les interfaces » pour Docker, ce n'est pas une adresse à ouvrir dans un navigateur.

**3. L'ADR 0002** (`docs/adr/0002-stack-compose.md`) justifie les choix de la stack : compose comme orchestrateur local, un service par responsabilité enchaînés par leurs codes de sortie, architecture médaillon, images construites et versions épinglées, supervision en modèle pull, secrets dans `.env`. Il assume aussi les limites (pas d'ordonnancement, secrets en clair, jobs non supervisés) et les évolutions prévues.

**Vérifications :**

```bash
# Dans le dépôt : chaîne idempotente
make
docker compose logs ingest load
#  ingest : Version … déjà ingérée : rien à faire
#  load   : Version … déjà chargée (9168 lignes) : rien à faire

# Le test du clone neuf : projet et volumes séparés
make down
cd /tmp && git clone <url-du-dépôt> enedis-clone && cd enedis-clone
cp .env.example .env
echo "COMPOSE_PROJECT_NAME=enedis-clone" >> .env
make

# Ménage du clone
make clean                                   # répondre « o »
cd ~ && rm -rf /tmp/enedis-clone
```

`COMPOSE_PROJECT_NAME` prend le pas sur le `name:` du fichier compose : le clone crée ses propres conteneurs et volumes (`enedis-clone_…`), sans toucher à ceux de la plateforme (`enedis_…`).

| Vérification | Résultat |
| --- | --- |
| `make` dans le dépôt | chaîne complète, `ingest` et `load` « rien à faire », dbt `PASS=40` |
| `make` dans un clone neuf | images construites, ingestion réelle depuis l'API, 40 tests réussis, Grafana accessible |
| Premier essai du clone | échec révélateur : `.env.example` sans retour à la ligne final (voir les pièges), corrigé dans le dépôt |

**À retenir :**

- **Le test du clone neuf trouve ce que le poste du développeur cache** : dans le dépôt, tout fonctionnait parce que le `.env` avait été écrit à la main.
- **Un nom de projet compose isole tout** : conteneurs, réseau et volumes sont préfixés par lui. C'est aussi par lui qu'on retrouve une stack dont le dossier a disparu (`docker compose -p <projet> down`).
- **Le Makefile est la documentation exécutable** : les commandes du README et celles qu'on lance sont les mêmes.

## Explorer la plateforme

| Outil | Adresse | Disponible |
| --- | --- | --- |
| Grafana | http://localhost:3000 (utilisateur `admin`, mot de passe de `.env`) | en continu |
| Prometheus | http://localhost:9090 | en continu |
| Documentation dbt et graphe de lignage | http://localhost:8080 | pendant que la commande ci-dessous tourne |
| Postgres | `localhost:${POSTGRES_HOST_PORT}`, identifiants de `.env` | en continu, via un client SQL (ici l'extension PostgreSQL de VS Code) |

```bash
# Documentation dbt : modèles, colonnes, tests et graphe de lignage raw → silver → gold
docker compose run --rm -p 8080:8080 --entrypoint sh dbt \
  -c "dbt docs generate && dbt docs serve --host 0.0.0.0 --port 8080 --no-browser"
```

`--entrypoint sh` remplace l'entrypoint `dbt` de l'image pour enchaîner deux commandes ; `--host 0.0.0.0` est indispensable, sinon le serveur n'écoute que sur le `localhost` du conteneur, injoignable depuis l'hôte.

Exemple de requête sur l'étoile :

```sql
select
    a.annee,
    c.libelle_categorie,
    sum(f.nb_sites)                                    as nb_sites,
    round(sum(f.conso_totale_mwh)::numeric / 1e6, 2)   as conso_twh,
    round((sum(f.conso_totale_mwh) / sum(f.nb_sites))::numeric, 2) as conso_moyenne_mwh
from gold.fct_consommation f
join gold.dim_annee     a using (annee)
join gold.dim_categorie c using (code_categorie)
where not a.est_avant_ventilation_secteurs
group by a.annee, c.libelle_categorie
order by a.annee, c.libelle_categorie;
```

## Bilan du kata 2

**Le résultat :** une plateforme de données complète, lancée par `make` depuis un clone neuf.

```text
API Enedis ─▶ ingest ─▶ bronze (Parquet) ─▶ load ─▶ raw ─▶ dbt ─▶ silver ─▶ gold (étoile)
                                                    │
                       postgres-exporter ─▶ Prometheus ─▶ Grafana
```

| Étape | Tag | Apport |
| --- | --- | --- |
| 0 | `k2-etape-0` | Postgres : volume, secrets hors du code, healthcheck |
| 1 | `k2-etape-1` | le job d'ingestion du kata 1 dans compose, volume nommé |
| 2 | `k2-etape-2` | chargement idempotent bronze → `raw`, échec propre ; constat 18 (noms tronqués) |
| 3 | `k2-etape-3` | dbt : silver et 20 tests issus des constats ; image dbt construite par le projet |
| 3b | `k2-etape-3b` | modélisation dimensionnelle : couches silver / gold, schéma en étoile, 40 tests |
| 4 | `k2-etape-4` | supervision provisionnée par fichiers, test de panne |
| 5 | `k2-etape-5` | Makefile, chaîne complète, test du clone neuf, ADR 0002 |

**Compétences travaillées :** docker compose (dépendances conditionnelles, volumes, réseaux, projets), conception de jobs idempotents, dbt (sources, modèles, seeds, tests génériques et singuliers, documentation), modélisation dimensionnelle (grain, clés de substitution, mesures additives, dimensions conformes), architecture médaillon, observabilité (Prometheus, exporters, Grafana provisionné), reproductibilité et documentation des décisions (ADR).

**Pour aller plus loin :** les évolutions listées dans l'ADR 0002 (secrets compose, orchestrateur, Pushgateway pour les jobs), puis le kata 3 (CI/CD avec GitHub Actions) et le passage sur AWS.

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
| `dbt deps` échoue au build avec le code 2, sans aucun message | `WORKDIR` crée `/usr/app` au nom de root et `COPY --chown` ne change que les fichiers copiés : l'utilisateur `app` ne peut pas y créer `dbt_packages/` | `mkdir /usr/app && chown app:app /usr/app` avant `WORKDIR` ; relancer avec `--progress=plain` pour voir les erreurs |
| `pull access denied for enedis-transform` après un build raté | Sans image locale, compose cherche l'image sur Docker Hub, où elle n'existe pas | Ce n'est pas une erreur à part : corriger le build |
| L'image `ghcr.io/dbt-labs/dbt-postgres` ne convient pas | Plus publiée après la version 1.9, trop ancienne pour la syntaxe `arguments:` des tests | Image dbt construite par le projet, versions épinglées |
| `http://localhost:9187/metrics` ne répond pas | Le port de l'exporter n'est pas publié (`9187/tcp` sans `0.0.0.0:…->` dans `docker compose ps`) | Passer par un autre conteneur : `docker compose exec prometheus wget -qO- http://postgres-exporter:9187/metrics` |
| Le test de panne ne montre rien | `docker compose stop` sans nom de service arrête toute la stack, supervision comprise | `docker compose stop postgres` |
| Nouveau mot de passe Grafana ignoré | `GF_SECURITY_ADMIN_PASSWORD` n'est lu qu'au premier démarrage, puis stocké dans le volume `grafana-data` | Le changer dans l'interface, ou recréer le volume |
| `invalid hostPort: 3000COMPOSE_PROJECT_NAME=…` dans le clone | `.env.example` sans retour à la ligne final : la variable ajoutée par `echo >>` s'est collée à la dernière ligne | Retour à la ligne final dans `.env.example` ; réglage VS Code « Files: Insert Final Newline » |
| Adresses en `http://0.0.0.0:3000` dans `make status` | `docker compose port` renvoie l'adresse d'écoute, pas une adresse à ouvrir ; les navigateurs récents la bloquent | `sed 's/0.0.0.0/localhost/'` dans le Makefile |
| Dossier du clone introuvable, mais sa stack tourne encore | `/tmp` peut être vidé par macOS ; les conteneurs, eux, vivent dans Docker | `docker compose -p enedis-clone down`, puis `docker volume rm` des volumes `enedis-clone_…` |
| `depends_on` en double dans `grafana` | Bloc collé à la fin du fichier au lieu de remplacer celui de `load` | Relire `docker compose config` ; une ligne vide entre services |