
## KATA 2

## Objectif
Une seule commande lance toute la chaîne : récupération des données Enedis, chargement dans Postgres, transformation en couche silver avec dbt, tests de qualité, et supervision dans Grafana.

• les briques de docker compose : services, réseaux, volumes nommés, variables et secrets ;
• l'ordre de démarrage avec depends_on et ses conditions (service_healthy, service_completed_successfully) ;
• le healthcheck, cette fois là où il a sa place : sur un service qui tourne en continu ;
• les jobs batch à côté des services permanents dans une même stack ;
• la traduction des 17 constats de ton exploration en modèles et en tests dbt ;
• l'observabilité « as code » : configuration de Prometheus et de Grafana versionnée dans Git.

## Architecture cible
Trois jobs batch s'enchaînent, chacun attendant que le précédent ait réussi. Deux familles de services tournent en continu à côté : la base de données et la supervision.


                 JOBS BATCH (démarrent, travaillent, s'arrêtent)

  API Enedis ──▶ [ ingest ] ──▶ volume « bronze » (Parquet)
                     │ réussite
                     ▼
                 [ load ] ──▶ Postgres, schéma raw (historique de toutes les versions)
                     │ réussite
                     ▼
                 [ dbt ] ──▶ Postgres, schémas staging et marts (silver) + tests

                 SERVICES PERMANENTS (tournent en continu, avec healthcheck)

  [ postgres ] ◀── [ postgres-exporter ] ◀── [ prometheus ] ◀── [ grafana ]
       ▲
       └── load et dbt n'attendent que lui soit « healthy »


Les choix structurants, à reprendre dans l'ADR 0002 :
• Un service par responsabilité. ingest ne sait rien de Postgres, load ne sait rien de l'API, dbt ne lit que Postgres. Chaque brique se teste et se relance seule.
• Le bronze reste en Parquet, dans un volume nommé partagé. Postgres reçoit une copie brute (raw) qui garde l'historique des versions, puis dbt construit la silver à partir de la version la plus récente.
• Postgres joue le rôle de l'entrepôt, en local et gratuitement. Sur AWS, ce rôle reviendra à S3 et Athena : les modèles dbt resteront presque identiques.


Comment on travaille au quotidien

Tout se pilote depuis la racine du dépôt (enedis-data-plateform/), là où se trouvera compose.yaml. Ce fichier connaît l'emplacement de chaque composant (./ingestion, ./load, ./transform, ./observability) :

Tu veux…	Où tu es	Commande
démarrer Postgres et la supervision	racine	docker compose up -d … (ils tournent en arrière-plan)
lancer un job (ingest, load, dbt)	racine	docker compose run --rm <service>
voir ce qui tourne	racine	docker compose ps -a
modifier le code d'un composant	ton éditeur	rien à lancer
lancer les tests unitaires d'un composant	cd load	pytest -q

L'option -d fait tourner Postgres, Prometheus et Grafana en arrière-plan : ils restent actifs pendant que tu travailles sur le reste, et ton terminal reste libre.

Mon conseil pratique : ouvre ton éditeur sur la racine du dépôt (dans VS Code : code . depuis enedis-data-plateform/), pour voir tous les composants d'un coup. Garde un terminal à la racine pour les commandes docker compose. Tu n'iras dans un sous-dossier que pour lancer les tests d'un composant.

Les images : deux familles

Chaque service de la stack tourne à partir d'une image, et il y en a deux sortes :

Les images que tu construis, à partir de ton propre code et de ton Dockerfile : ingest (kata 1) et load. Dans compose.yaml, elles se déclarent avec build: ./ingestion.
Les images que tu télécharges toutes prêtes : Postgres, Prometheus, Grafana, l'exporter et dbt. Personne ne réécrit Postgres : on prend l'image publiée par ses auteurs. Dans compose.yaml, elles se déclarent avec image: ….

Grafana a bien une image officielle : grafana/grafana, publiée sur Docker Hub par Grafana Labs eux-mêmes. La nuance vient sans doute du vocabulaire de Docker Hub :

« Docker Official Image » : un petit catalogue d'images maintenues avec Docker, qui s'écrivent sans préfixe (postgres, python) ;
« Verified Publisher » : des images publiées directement par l'éditeur du logiciel, avec un préfixe à son nom (grafana/grafana, prom/prometheus).

Les deux sont des sources sûres. Les images ne sont pas toutes sur Docker Hub, d'ailleurs : celle de dbt est sur GHCR (le registre de GitHub, ghcr.io/dbt-labs/…) et celle de l'exporter sur Quay (quay.io/prometheuscommunity/…). Dans tous les cas, la règle du kata 1 s'applique : épingle une version précise, jamais latest.

On commence : l'étape 0

Crée un .gitignore à la racine. Celui d'ingestion/ ne protège que ce dossier :
bash
printf ".env\n.DS_Store\n" > .gitignore
Crée .env.example, puis ta copie .env, avec les contenus de l'étape 0 du kata. Remplace le mot de passe dans .env.
Crée compose.yaml, avec uniquement le service postgres de l'étape 0.
1. Lance et vérifie :

docker compose config        # relis le résultat : les variables doivent être remplacées
docker compose up -d postgres # postgres en arriere plan
docker compose ps            # attends que STATUS passe à « healthy »

2. Le test de persistance

docker compose exec postgres psql -U enedis -d enedis -c "create table test(id int); insert into test values (1);"
docker compose down              # supprime les conteneurs, PAS le volume
docker compose up -d postgres
docker compose exec postgres psql -U enedis -d enedis -c "select * from test;"   # la ligne est toujours là
docker compose down -v           # -v supprime AUSSI les volumes : la table disparaît

À comprendre :
• Le healthcheck a enfin sa place. Postgres est un service qui tourne en continu, et il met quelques secondes à accepter des connexions après le démarrage du conteneur. « Conteneur démarré » ne veut pas dire « service prêt » : c'est précisément ce que pg_isready vérifie. Les étapes suivantes s'en serviront pour faire attendre load et dbt.
• $$ dans le healthcheck : un $ simple serait remplacé par compose au moment de lire le fichier. Le $$ laisse passer un $ littéral, que le shell du conteneur remplacera lui-même.
• Volume nommé : les données vivent dans un espace géré par Docker, indépendant du conteneur. down les conserve, down -v les détruit. Retiens bien la différence : -v sur une vraie base, c'est une perte de données.
• Pourquoi postgres:17 et pas 18 : à partir de la version 18, l'image officielle range ses données à un autre emplacement, et le montage /var/lib/postgresql/data ne correspond plus. Si tu choisis la 18, vérifie dans sa documentation le chemin à monter.
• Les secrets dans .env sont une première étape. Compose propose aussi une rubrique secrets: qui monte les mots de passe comme des fichiers plutôt que comme des variables d'environnement, visibles avec docker inspect. Garde-la en tête pour l'ADR.

Commit : feat(compose): postgres avec volume et healthcheck, tag k2-etape-0.

Error response from daemon: ports are not available: exposing port TCP 0.0.0.0:5432 -> 127.0.0.1:0: listen tcp 0.0.0.0:5432: bind: address already in use
NAME      IMAGE     COMMAND   SERVICE   CREATED   STATUS    PORTS

le port est deja occupe

identifions l'occupant

lsof -nP -iTCP:5432 -sTCP:LISTEN
docker ps --format "table {{.Names}}\t{{.Ports}}"

ne montre rien
passons en sudo
sudo lsof -nP -iTCP:5432 -sTCP:LISTEN
--> en effet un postgres sans doute local occupant le port5432
changement pour 5433 mais 5433 aussi occupé

- Vérifions d'un coup tous les ports tenus par un Postgres :
sudo lsof -nP -iTCP -sTCP:LISTEN | grep postgres
choix d'un port hors de portee
ds le compose.yaml
    ports:
      - "${POSTGRES_HOST_PORT:-15432}:5432"
le "-" devant 1543 indique valeur par defaut


* test de persistance / remplacer enedis par mes valeurs user et database

# 1. Crée une table avec une ligne
docker compose exec postgres psql -U enedis -d enedis -c "create table test(id int); insert into test values (1);"

# 2. Supprime le conteneur (mais pas le volume)
docker compose down

# 3. Recrée-le : la ligne doit toujours être là
docker compose up -d postgres
docker compose exec postgres psql -U enedis -d enedis -c "select * from test;"

# 4. Supprime conteneur ET volume : cette fois, tout disparaît
docker compose down -v

À comprendre :
• Le healthcheck a enfin sa place. Postgres est un service qui tourne en continu, et il met quelques secondes à accepter des connexions après le démarrage du conteneur. « Conteneur démarré » ne veut pas dire « service prêt » : c'est précisément ce que pg_isready vérifie. Les étapes suivantes s'en serviront pour faire attendre load et dbt.
• $$ dans le healthcheck : un $ simple serait remplacé par compose au moment de lire le fichier. Le $$ laisse passer un $ littéral, que le shell du conteneur remplacera lui-même.
• Volume nommé : les données vivent dans un espace géré par Docker, indépendant du conteneur. down les conserve, down -v les détruit. Retiens bien la différence : -v sur une vraie base, c'est une perte de données.
• Pourquoi postgres:17 et pas 18 : à partir de la version 18, l'image officielle range ses données à un autre emplacement, et le montage /var/lib/postgresql/data ne correspond plus. Si tu choisis la 18, vérifie dans sa documentation le chemin à monter.
• Les secrets dans .env sont une première étape. Compose propose aussi une rubrique secrets: qui monte les mots de passe comme des fichiers plutôt que comme des variables d'environnement, visibles avec docker inspect. Garde-la en tête pour l'ADR.
Commit : feat(compose): postgres avec volume et healthcheck, tag k2-etape-0.