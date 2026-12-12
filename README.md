stack : docker python 

Topic : Ingestion conversion en parquet + testing + Containeurisation

Objectif de cet exercice : A partir d'un jeu de données récupéré sur la plateforme Open Data d'ENEDIS (consommation annuelle par commune avec son identifiant), j'ajoute des métadonnées d'ingestion et l'écrit en parquet. 
https://opendata.enedis.fr/datasets/consommation-electrique-par-secteur-dactivite-region

https://www.data.gouv.fr/datasets/agregats-segmentes-de-consommation-electrique-au-pas-1-2-h-des-points-de-soutirage-36kva-maille-regionale


Jeu de données retenu

Pour ce kata : consommation-electrique-par-secteur-dactivite-region, la consommation électrique annuelle par secteur d'activité (résidentiel, tertiaire, industrie, agriculture), par région, depuis 2011. Le volume est faible quelques milliers de lignes.

Pour la suite du fil rouge : les agrégats de consommation au pas d'une demi-heure des points de soutirage ≤ 36 kVA, à la maille régionale (volumes, courbes de charge moyennes et nombre de clients, par profil et plage de puissance). C'est une vraie série temporelle volumineuse, idéale pour le partitionnement, le chargement incrémental et les backfills. Plus tard, tu pourras rejouer les demi-heures pour simuler un flux en streaming.
Pourquoi pas la commune ou l'IRIS dès maintenant ? Plus de volume, mais rien de plus à apprendre sur Docker, et des tests plus lents. Tu passeras à la commune en changeant seulement DATASET_ID : c'est tout l'intérêt de la configuration par variables d'environnement.

Ce que dit l'API : ce jeu de données est virtuel ("isVirtual": true). Il assemble deux jeux de données « enfants » et exclut les lignes dont code_region vaut Fr (le total national). Un jeu virtuel n'a pas de fichier propre : on le lit donc ligne par ligne avec /lines, en suivant la pagination next. Aucune clé d'API n'est nécessaire. Deux points à noter pour la couche silver : annee est publiée en texte, et le total national exclu ici montre qu'une source peut mélanger lignes de détail et lignes agrégées.


Informations en addition à reformuler :

Tout est bon : la réponse contient bien total, next et results, donc le script peut s'utiliser tel quel. Avec 9 168 lignes et des pages de 1 000, il fera une dizaine d'appels, très loin des limites de l'API.

Ta réponse montre aussi quatre choses à noter dans tes notes de kata :

La pagination utilise un curseur. Le paramètre after=2,857923 reprend après la dernière ligne lue, au lieu de sauter un nombre de lignes. Si les données changent pendant la lecture, tu ne risques ni doublon ni ligne sautée. C'est une question qu'on pose souvent en entretien (pagination par décalage ou par curseur).
Le lien next pointe vers un autre identifiant (rgx2jrlx...), l'identifiant interne du jeu de données plutôt que son nom lisible. C'est sans conséquence, puisque le script suit next tel quel. C'est justement pour ça qu'il vaut mieux ne jamais reconstruire soi-même l'URL de la page suivante.
Une colonne est absente de certaines lignes. code_secteur_naf2 manque dans la première ligne et apparaît dans la deuxième. pandas remplit les trous automatiquement, mais c'est un premier exemple concret d'évolution de schéma à gérer en silver.
Les colonnes qui commencent par _ (_id, _i, _rand, _score) sont des colonnes techniques de Data Fair. Garde-les en bronze, qui doit rester brut, et retire-les en silver. Note aussi code_grand_secteur = "INCONNU" et nombre_de_mailles_secretisees, la règle de secret statistique dont parlent les descriptions Enedis. Ce sont deux bons candidats pour tes futurs tests de qualité de données.


Arborescence choisi

ingestion/
├── src/ingest.py
├── tests/test_ingest.py
├── requirements.txt
└── Dockerfile
└── README.md



Choix de conception :

- Configuration uniquement par des variables d'environnement (principe 12- factor) :
le même code tourne en local, dans Docker, dans Airflow ou sur AWS

- Partition par version publiée (finalizedAt) plutôt que par date d'ingestion : le job est idempotent. Relancé dix fois, il n'écrit qu'une fois par version publiée par Enedis.

- Contrôle du nombre de lignes et écriture atomique : un chargement incomplet fait échouer le job (code de sortie 1) au lieu de laisser un fichier tronqué dans le bronze.

!!!Avant de toucher à Docker, vérifie que le script tourne en local dans un venv. Ajoute un petit test sur add_metadata dans tests/test_ingest.py : il servira à l'étape 5.

(- pas de sortie partitionnée par date d'ingestion ici
cela permet de rejouer le job sans écraser l'historique) mais l'historique est garanti en grande partie

Ce qui est garanti

Une nouvelle version ne remplace jamais une ancienne. Chaque version publiée par Enedis s'écrit dans sa propre partition version=..., et le script ne modifie jamais une partition existante. Le bronze s'enrichit d'une version à l'autre sans perdre l'historique.
Relancer le job sur la même version ne fait rien. La partition existe déjà, donc le job s'arrête avant même d'appeler /lines. Tu peux le rejouer autant de fois que tu veux.

Limite 1 : impossible de rattraper une version passée

La doc de l'API que tu as collée le précise : finalizedAt ne permet pas de consulter une version antérieure. L'API sert toujours la version actuelle. Ton historique commence donc le jour où le job tourne pour la première fois, et une version publiée pendant que le job était arrêté est perdue. Deux conséquences :

le job doit tourner régulièrement (une fois par semaine suffit, vu que les données sont annuelles) ;
le bronze est la seule copie de l'historique, il ne faut jamais le supprimer.

Limite 2 : une mise à jour peut tomber pendant la lecture

La doc prévient aussi que si le jeu de données est mis à jour pendant une série de requêtes, certaines réponses peuvent déjà contenir les nouvelles données. Le script lirait alors un mélange de deux versions et le rangerait sous l'ancienne. Le contrôle du nombre de lignes ne détecte pas forcément ce cas. La parade est simple : relire finalizedAt après la dernière page, et faire échouer le job si la version a changé. La relance suivante récupérera proprement la nouvelle version.

Limite 3 : pas de réingestion volontaire

Si tu veux réingérer une version (fichier abîmé, colonnes techniques ajoutées dans add_metadata…), le script refuse puisque la partition existe. Tu peux ajouter une variable FORCE_REINGEST=true qui réécrit la partition. Fais-le en connaissance de cause : c'est le seul cas où le job écrase des données, et c'est une option à mentionner dans ton ADR.

À noter pour la suite sur AWS

Sur S3, target.exists() et rename ne se comportent pas comme sur un disque local : S3 n'a pas de vrai renommage. Il faudra repenser l'écriture atomique, par exemple en écrivant d'abord le fichier de données, puis un petit fichier marqueur _SUCCESS dont la présence indique que la version est complète. Dans Airflow, limite aussi le DAG à une exécution simultanée (max_active_runs=1), pour que deux exécutions ne puissent pas écrire la même version en même temps.

Je peux ajouter au script du kata la vérification de version après lecture et l'option FORCE_REINGEST.



Lancer le script en local

- constituer un .gitignore
- créer et activer le venv, puis installer les dépendances ;
- test du script d'ingestion en local deux fois pour vérifier qu'il marche ;

Bash
cd ingestion
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt pytest

DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
OUTPUT_DIR=./data/bronze \
python src/ingest.py

Tu devrais voir passer une dizaine de lignes de log (« 1000 / 9168 lignes récupérées »…), puis le chemin du fichier Parquet écrit. Relance la même commande : le script doit répondre que la version est déjà ingérée. Si c'est le cas, ton script est prêt et tu peux passer à l'étape 0 du kata.

OUTPUT_DIR=./data/bronze est indispensable hors de Docker : sans lui, le script tenterait d'écrire dans /data à la racine du disque. Inutile de créer le dossier data/ : le script le crée lui-même. Dans le conteneur, c'est l'option -v "$(pwd)/data:/data" de docker run qui relie ce même dossier à /data.
Résultat attendu : une dizaine de lignes de log (« 1000 / 9168 lignes récupérées »…), puis le chemin du fichier Parquet. Relance la même commande : le script doit répondre que la version est déjà ingérée. Si c'est le cas, passe à l'étape 0.


- Creer à la racine le fichier pytest.ini
- Ecrire le test pytest : test unitaire sur metadata
- scripts test dans repertoire tests 

Bash
pytest -q puis faire un 2e commit


A chaque etape on va modifier, reconstruire, mesurer, commiter avec les commandes suivantes

Bash
# Taille de l'image
docker images enedis-ingest --format "{{.Tag}} {{.Size}}"

# Temps de build (relance après avoir modifié UNIQUEMENT src/ingest.py)
time docker build -t enedis-ingest:etapeN .

# Couches et ce qui les alourdit
docker history enedis-ingest:etapeN

# Pour lanceer le conteneur a n'importe quel étape :

docker run --rm -e DATASET_ID=<ton_dataset> -v "$(pwd)/data:/data" enedis-ingest:etapeN


- etape 0 : Dockerfile naïf

bash
time docker build -t enedis-ingest:etape0 .
docker images enedis-ingest --format "{{.Tag}} {{.Size}}"

==>

What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape0 .  6.08s user 4.60s system 1% cpu 14:00.37 total
etape0 1.74GB
explication :
Ces chiffres sont parlants, et ils sont plus élevés que l'ordre de grandeur que j'avais annoncé (1,2 Go), ce qui les rend encore plus instructifs.

Pourquoi 1,74 Go ? Ma décomposition probable :

environ 1 Go pour l'image python:3.13 complète, avec compilateurs et outils de développement ;
environ 300 Mo pour pandas et pyarrow installés par pip ;
encore plusieurs centaines de Mo copiés par COPY . /app, notamment ton .venv/, qui contient une deuxième copie de pandas et pyarrow, plus .git/ et data/.

Pourquoi 14 minutes ? Le 1% cpu est l'indice : ta machine a passé ces 14 minutes à attendre le réseau, pas à calculer. C'est surtout le téléchargement de l'image de base, puis celui des paquets Python. Ce premier temps n'est donc pas représentatif. Le chiffre intéressant est celui du rebuild, puisque l'image de base est maintenant en cache.

Le message docker scout quickview qui s'est affiché est une suggestion de Docker pour scanner les vulnérabilités.


Il fonctionne mais est très lourd ...
Il fonctionne. Mesure la taille et le temps de rebuild après une modification d'une ligne de ingest.py. Les dépendances se réinstallent à chaque changement de code.
À comprendre : chaque instruction crée une couche ; dès qu'une couche change, toutes les suivantes sont reconstruites. Ici, COPY . /app change à chaque modification de code, donc le pip install qui suit est rejoué.

# 3. Lancer le conteneur sur un dossier vierge
docker run --rm \
  -e DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
  -v "$(pwd)/data-docker:/data" \
  enedis-ingest:etape0

# 4. Ajouter "# kata etape 0" en haut de src/ingest.py, puis :
time docker build -t enedis-ingest:etape0 .

# 5. Voir ce qui a été copié dans l'image
docker run --rm enedis-ingest:etape0 ls -la /app


                                                                                                                                                                        
View build details: docker-desktop://dashboard/build/desktop-linux/desktop-linux/uxlqsc4li4x3bxak2rn98j6by                                                              

What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape0 .  1.50s user 0.94s system 0% cpu 5:46.63 total
total 64
drwxr-xr-x 9 root root  4096 Dec 12 00:25 .
drwxr-xr-x 1 root root  4096 Dec 12 00:31 ..
drwxr-xr-x 7 root root  4096 Dec 11 23:58 .git
-rw-r--r-- 1 root root    51 Dec 11 22:46 .gitignore
drwxr-xr-x 3 root root  4096 Dec 11 23:35 .pytest_cache
drwxr-xr-x 5 root root  4096 Dec 11 23:09 .venv
-rw-r--r-- 1 root root   109 Dec 11 22:50 Dockerfile
-rw-r--r-- 1 root root 11067 Dec 12 00:20 README.md
drwxr-xr-x 3 root root  4096 Dec 11 23:16 data
drwxr-xr-x 3 root root  4096 Dec 12 00:25 data-docker
-rw-r--r-- 1 root root    25 Dec 11 23:31 pytest.ini
-rw-r--r-- 1 root root    46 Dec 11 20:49 requirements.txt
drwxr-xr-x 3 root root  4096 Dec 11 23:45 src
drwxr-xr-x 3 root root  4096 Dec 11 23:45 tests


data-docker/ sur le Mac.

resultat

2. Le chiffre clé de l'étape : 5 min 46 pour un simple commentaire ajouté

Dans les logs du build :

CACHED [1/4] FROM python:3.13 : l'image de base est réutilisée, ce qui prend 0 seconde ;
[2/4] COPY . /app : la couche est refaite, puisque ingest.py a changé ;
[4/4] RUN pip install : 343 secondes, car cette couche vient après le COPY qui a changé, donc Docker la refait aussi.

Résultat : tu as réinstallé pandas et pyarrow pour avoir ajouté une ligne de commentaire. Dans une CI qui reconstruit l'image à chaque commit, ce serait près de 6 minutes perdues à chaque fois. L'étape 2 ramènera ce temps à quelques secondes, simplement en changeant l'ordre des lignes.

3. Ce que contient /app : tout ton projet, y compris ce qui ne devrait pas y être

Dans l'image	Problème
.venv/	une deuxième copie de pandas et pyarrow, compilée pour macOS et inutilisable dans un conteneur Linux
.git/	tout l'historique de ton dépôt, qui pourrait contenir un secret commité par erreur
data/ et data-docker/	des données dans une image de code : l'image grossit avec les données
.pytest_cache/	des fichiers temporaires sans intérêt

Note que ton .gitignore n'a eu aucun effet ici : Docker ne le lit pas. Il lit uniquement le .dockerignore, et le build indique transferring context: 2B, signe que ce fichier est vide ou absent.

Chiffrons le poids de ces dossiers :
bash
docker run --rm enedis-ingest:etape0 du -sh /app/.venv /app/.git /app/data /app/data-docker
249M    /app/.venv
280K    /app/.git
608K    /app/data
608K    /app/data-docker


- Étape 1 — Image de base et .dockerignore
• Remplace python:3.13 par python:3.13-slim dans le dockerfile.
• Crée un .dockerignore : .git, .venv, __pycache__, data/, *.parquet, .env.
À comprendre : l'image complète embarque des compilateurs et des outils inutiles en production. Le .dockerignore réduit le contexte envoyé au daemon et empêche de copier par erreur un .env ou des données dans l'image. Note aussi pourquoi tu n'as pas choisi alpine : les wheels de pandas et pyarrow ne sont pas prévues pour musl, donc compilation longue ou échec.

time docker build -t enedis-ingest:etape1 .
docker images enedis-ingest --format "{{.Tag}} {{.Size}}"
docker run --rm enedis-ingest:etape1 ls -la /app


Le build sera encore long, car Docker doit télécharger l'image slim puis réinstaller pandas et pyarrow.
La taille devrait nettement baisser, et ls -la /app ne doit plus montrer .git/, .venv/ ni les dossiers de données.
La ligne transferring context du build devrait afficher quelques Ko au lieu de tout ton projet.

resultat


View build details: docker-desktop://dashboard/build/desktop-linux/desktop-linux/6gyj6kecgzjerf0q72dskuujk

What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape1 .  1.78s user 1.02s system 0% cpu 6:32.96 total
etape1 505MB
etape0 1.74GB
total 44
drwxr-xr-x 4 root root  4096 Dec 12 01:01 .
drwxr-xr-x 1 root root  4096 Dec 12 01:07 ..
-rw-r--r-- 1 root root   114 Dec 12 00:59 Dockerfile
-rw-r--r-- 1 root root 15009 Dec 12 01:00 README.md
-rw-r--r-- 1 root root    25 Dec 11 23:31 pytest.ini
-rw-r--r-- 1 root root    46 Dec 11 20:49 requirements.txt
drwxr-xr-x 3 root root  4096 Dec 11 23:45 src
drwxr-xr-x 3 root root  4096 Dec 11 23:45 tests


commandes pour vérifier le nombre de couches et les vulnérabilités

# Nombre de couches du système de fichiers
docker image inspect enedis-ingest:etape0 --format '{{len .RootFS.Layers}}'
docker image inspect enedis-ingest:etape1 --format '{{len .RootFS.Layers}}'

# Vulnérabilités critiques et hautes
docker scout quickview enedis-ingest:etape0
docker scout quickview enedis-ingest:etape1
10
7
    i New version 1.30.0 available (installed version is 1.19.0) at https://github.com/docker/scout-cli
Log in with your Docker ID or email address to use docker scout.

If you don't have a Docker ID, head over to https://hub.docker.com to
create one. You can log in with your password or a Personal Access Token (PAT)
by running docker login.
Using a limited-scope PAT grants better security and is required for organizations
using SSO. Learn more at https://docs.docker.com/go/access-tokens/

You can also log in using Docker Desktop.
    i New version 1.30.0 available (installed version is 1.19.0) at https://github.com/docker/scout-cli
Log in with your Docker ID or email address to use docker scout.

If you don't have a Docker ID, head over to https://hub.docker.com to
create one. You can log in with your password or a Personal Access Token (PAT)
by running docker login.
Using a limited-scope PAT grants better security and is required for organizations
using SSO. Learn more at https://docs.docker.com/go/access-tokens/

You can also log in using Docker Desktop.

docker scout quickview affiche un résumé du type 0C 2H 15M 80L, soit critiques, hautes, moyennes et basses. Pour le tableau, note les deux premiers chiffres. Attends-toi à beaucoup moins de vulnérabilités avec slim, puisque l'image embarque beaucoup moins de logiciels.

# pour eviter de passer par desktop
brew install trivy
trivy image --severity CRITICAL,HIGH enedis-ingest:etape0
trivy image --severity CRITICAL,HIGH enedis-ingest:etape1

ou passage par docker avec
docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:etape1



Report Summary

┌──────────────────────────────────────────────────────────────────────────────────┬────────────┬─────────────────┬─────────┐
│                                      Target                                      │    Type    │ Vulnerabilities │ Secrets │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ enedis-ingest:etape1 (debian 13.8)                                               │   debian   │       56        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ Python                                                                           │ python-pkg │        5        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/certifi-2026.11.20.dist-info/METADATA     │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/charset_normalizer-3.5.3.dist-info/METAD- │ python-pkg │        0        │    -    │
│ ATA                                                                              │            │                 │         │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/idna-3.22.dist-info/METADATA              │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/numpy-2.5.5.dist-info/METADATA            │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/pandas-2.2.3.dist-info/METADATA           │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/pip-26.2.2.dist-info/METADATA             │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/pyarrow-18.1.0.dist-info/METADATA         │ python-pkg │        1        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/python_dateutil-4.0.0.dist-info/METADATA  │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/pytz-2026.6.dist-info/METADATA            │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/requests-2.32.3.dist-info/METADATA        │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/tzdata-2026.6.dist-info/METADATA          │ python-pkg │        0        │    -    │
├──────────────────────────────────────────────────────────────────────────────────┼────────────┼─────────────────┼─────────┤
│ usr/local/lib/python3.13/site-packages/urllib3-2.8.0.dist-info/METADATA          │ python-pkg │        0        │    -    │
└──────────────────────────────────────────────────────────────────────────────────┴────────────┴─────────────────┴─────────┘
Legend:
- '-': Not scanned
- '0': Clean (no security findings detected)


enedis-ingest:etape1 (debian 13.8)
==================================
Total: 56 (HIGH: 56, CRITICAL: 0)

┌─────────────────────────┬─────────────────┬──────────┬──────────────┬───────────────────────────────────┬──────────────────────┬──────────────────────────────────────────────────────────────┐
│         Library         │  Vulnerability  │ Severity │    Status    │         Installed Version         │    Fixed Version     │                            Title                             │
├─────────────────────────┼─────────────────┼──────────┼──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ bsdutils                │ CVE-2026-76642  │ HIGH     │ affected     │ 1:2.41.5-0+deb13u1                │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libacl1                 │ CVE-2026-54369  │          │              │ 2.3.2-2+b1                        │                      │ acl: Symlink traversal privilege escalation via libacl       │
│                         │                 │          │              │                                   │                      │ functions                                                    │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-54369                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libblkid1               │ CVE-2026-76642  │          │              │ 2.41.5-0+deb13u1                  │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libc-bin                │ CVE-2026-136270 │          │ fixed        │ 2.41-12+deb13u5                   │ 2.41-12+deb13u6      │ glibc: Privilege escalation in AT_SECURE programs using      │
│                         │                 │          │              │                                   │                      │ OUTPUT_CHARSET environment variable                          │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-136270                  │
├─────────────────────────┤                 │          │              │                                   │                      │                                                              │
│ libc6                   │                 │          │              │                                   │                      │                                                              │
│                         │                 │          │              │                                   │                      │                                                              │
│                         │                 │          │              │                                   │                      │                                                              │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ liblastlog2-2           │ CVE-2026-76642  │          │ affected     │ 2.41.5-0+deb13u1                  │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libmount1               │ CVE-2026-76642  │          │              │                                   │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libncursesw6            │ CVE-2025-69720  │          │              │ 6.5+20250216-2                    │                      │ ncurses: ncurses: Buffer overflow vulnerability may lead to  │
│                         │                 │          │              │                                   │                      │ arbitrary code execution.                                    │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2025-69720                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libsmartcols1           │ CVE-2026-76642  │          │              │ 2.41.5-0+deb13u1                  │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libsqlite3-0            │ CVE-2026-119373 │          │              │ 3.46.1-7+deb13u2                  │                      │ sqlite: sqlite: Denial of service via heap-based buffer      │
│                         │                 │          │              │                                   │                      │ overflow in FTS5                                             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-119373                  │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-119374 │          │              │                                   │                      │ sqlite: sqlite: Arbitrary code execution via corrupted FTS5  │
│                         │                 │          │              │                                   │                      │ index                                                        │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-119374                  │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-119379 │          │              │                                   │                      │ sqlite: sqlite: Arbitrary code execution via crafted session │
│                         │                 │          │              │                                   │                      │ changesets                                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-119379                  │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libssl3t64              │ CVE-2026-107494 │          │ fixed        │ 3.5.9-1~deb13u1                   │ 3.5.10-1~deb13u1     │ openssl: OpenSSL: Denial of Service via unbounded QUIC frame │
│                         │                 │          │              │                                   │                      │ queueing                                                     │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-107494                  │
│                         ├─────────────────┤          │              │                                   │                      ├──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-124709 │          │              │                                   │                      │ openssl: openssl: Denial of Service via memory leak in QUIC  │
│                         │                 │          │              │                                   │                      │ stream handling...                                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-124709                  │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libsystemd0             │ CVE-2026-16742  │          │ affected     │ 257.13-1~deb13u1                  │                      │ systemd: systemd-homed: Local privilege escalation via       │
│                         │                 │          │              │                                   │                      │ missing home-record signature verification                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-16742                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libtinfo6               │ CVE-2025-69720  │          │              │ 6.5+20250216-2                    │                      │ ncurses: ncurses: Buffer overflow vulnerability may lead to  │
│                         │                 │          │              │                                   │                      │ arbitrary code execution.                                    │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2025-69720                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libudev1                │ CVE-2026-16742  │          │              │ 257.13-1~deb13u1                  │                      │ systemd: systemd-homed: Local privilege escalation via       │
│                         │                 │          │              │                                   │                      │ missing home-record signature verification                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-16742                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libuuid1                │ CVE-2026-76642  │          │              │ 2.41.5-0+deb13u1                  │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ libzstd1                │ CVE-2026-124851 │          │ fixed        │ 1.5.7+dfsg-1                      │ 1.5.7+dfsg-1+deb13u1 │ zstd: Zstandard Information Disclosure via Uninitialized     │
│                         │                 │          │              │                                   │                      │ Buffer                                                       │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-124851                  │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ login                   │ CVE-2026-76642  │          │ affected     │ 1:4.16.0-2+really2.41.5-0+deb13u1 │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ mount                   │ CVE-2026-76642  │          │              │ 2.41.5-0+deb13u1                  │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
├─────────────────────────┼─────────────────┤          │              ├───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ ncurses-base            │ CVE-2025-69720  │          │              │ 6.5+20250216-2                    │                      │ ncurses: ncurses: Buffer overflow vulnerability may lead to  │
│                         │                 │          │              │                                   │                      │ arbitrary code execution.                                    │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2025-69720                   │
├─────────────────────────┤                 │          │              │                                   ├──────────────────────┤                                                              │
│ ncurses-bin             │                 │          │              │                                   │                      │                                                              │
│                         │                 │          │              │                                   │                      │                                                              │
│                         │                 │          │              │                                   │                      │                                                              │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ openssl                 │ CVE-2026-107494 │          │ fixed        │ 3.5.9-1~deb13u1                   │ 3.5.10-1~deb13u1     │ openssl: OpenSSL: Denial of Service via unbounded QUIC frame │
│                         │                 │          │              │                                   │                      │ queueing                                                     │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-107494                  │
│                         ├─────────────────┤          │              │                                   │                      ├──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-124709 │          │              │                                   │                      │ openssl: openssl: Denial of Service via memory leak in QUIC  │
│                         │                 │          │              │                                   │                      │ stream handling...                                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-124709                  │
├─────────────────────────┼─────────────────┤          │              │                                   │                      ├──────────────────────────────────────────────────────────────┤
│ openssl-provider-legacy │ CVE-2026-107494 │          │              │                                   │                      │ openssl: OpenSSL: Denial of Service via unbounded QUIC frame │
│                         │                 │          │              │                                   │                      │ queueing                                                     │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-107494                  │
│                         ├─────────────────┤          │              │                                   │                      ├──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-124709 │          │              │                                   │                      │ openssl: openssl: Denial of Service via memory leak in QUIC  │
│                         │                 │          │              │                                   │                      │ stream handling...                                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-124709                  │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ perl-base               │ CVE-2026-9538   │          │ fix_deferred │ 5.40.1-6+deb13u1                  │                      │ perl-Archive-Tar: perl-Archive-Tar: Denial of Service via    │
│                         │                 │          │              │                                   │                      │ crafted tar header with large entry...                       │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-9538                    │
├─────────────────────────┼─────────────────┤          ├──────────────┼───────────────────────────────────┼──────────────────────┼──────────────────────────────────────────────────────────────┤
│ util-linux              │ CVE-2026-76642  │          │ affected     │ 2.41.5-0+deb13u1                  │                      │ util-linux: util-linux: failed external mount helper still   │
│                         │                 │          │              │                                   │                      │ runs privileged X-mount post-hooks                           │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-76642                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78408  │          │              │                                   │                      │ util-linux: util-linux: nsenter --join-cgroup leaks root     │
│                         │                 │          │              │                                   │                      │ cgroup migration authority                                   │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78408                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78409  │          │              │                                   │                      │ util-linux: util-linux: X-mount.subdir detached-tree         │
│                         │                 │          │              │                                   │                      │ resolution can escape via intermediate symlinks              │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78409                   │
│                         ├─────────────────┤          │              │                                   ├──────────────────────┼──────────────────────────────────────────────────────────────┤
│                         │ CVE-2026-78410  │          │              │                                   │                      │ util-linux: util-linux: restricted bind mounts do not pin    │
│                         │                 │          │              │                                   │                      │ the source, allowing X-mount.owner/group/mode...             │
│                         │                 │          │              │                                   │                      │ https://avd.aquasec.com/nvd/cve-2026-78410                   │
└─────────────────────────┴─────────────────┴──────────┴──────────────┴───────────────────────────────────┴──────────────────────┴──────────────────────────────────────────────────────────────┘

Python (python-pkg)
===================
Total: 6 (HIGH: 6, CRITICAL: 0)

┌────────────────────┬─────────────────────┬──────────┬────────┬───────────────────┬───────────────┬────────────────────────────────────────────────────────────┐
│      Library       │    Vulnerability    │ Severity │ Status │ Installed Version │ Fixed Version │                           Title                            │
├────────────────────┼─────────────────────┼──────────┼────────┼───────────────────┼───────────────┼────────────────────────────────────────────────────────────┤
│ msgpack            │ CVE-2026-114613     │ HIGH     │ fixed  │ 1.1.2             │ 1.2.3         │ msgpack: msgpack: Denial of Service via memory leak during │
│                    │                     │          │        │                   │               │ map deserialization                                        │
│                    │                     │          │        │                   │               │ https://avd.aquasec.com/nvd/cve-2026-114613                │
│                    ├─────────────────────┤          │        │                   ├───────────────┼────────────────────────────────────────────────────────────┤
│                    │ GHSA-6v7p-g79w-8964 │          │        │                   │ 1.2.1         │ MessagePack for Python: Out-of-bounds read / crash on      │
│                    │                     │          │        │                   │               │ Unpacker reuse after a...                                  │
│                    │                     │          │        │                   │               │ https://github.com/advisories/GHSA-6v7p-g79w-8964          │
├────────────────────┼─────────────────────┤          │        ├───────────────────┼───────────────┼────────────────────────────────────────────────────────────┤
│ pyarrow (METADATA) │ CVE-2026-25087      │          │        │ 18.1.0            │ 23.0.1        │ apache-arrow: Apache Arrow C++: Denial of Service via Use  │
│                    │                     │          │        │                   │               │ After Free vulnerability...                                │
│                    │                     │          │        │                   │               │ https://avd.aquasec.com/nvd/cve-2026-25087                 │
├────────────────────┼─────────────────────┤          │        ├───────────────────┼───────────────┼────────────────────────────────────────────────────────────┤
│ setuptools         │ CVE-2025-47273      │          │        │ 70.3.0            │ 78.1.1        │ setuptools: Path Traversal Vulnerability in setuptools     │
│                    │                     │          │        │                   │               │ PackageIndex                                               │
│                    │                     │          │        │                   │               │ https://avd.aquasec.com/nvd/cve-2025-47273                 │
├────────────────────┼─────────────────────┤          │        ├───────────────────┼───────────────┼────────────────────────────────────────────────────────────┤
│ urllib3            │ CVE-2026-97687      │          │        │ 2.7.0             │ 2.8.0         │ urllib3: urllib3: Traffic interception via HTTPS proxy TLS │
│                    │                     │          │        │                   │               │ configuration override                                     │
│                    │                     │          │        │                   │               │ https://avd.aquasec.com/nvd/cve-2026-97687                 │
│                    ├─────────────────────┤          │        │                   │               ├────────────────────────────────────────────────────────────┤
│                    │ CVE-2026-97689      │          │        │                   │               │ urllib3: urllib3: Denial of Service via unbounded memory   │
│                    │                     │          │        │                   │               │ allocation in chunk parser...                              │
│                    │                     │          │        │                   │               │ https://avd.aquasec.com/nvd/cve-2026-97689                 │

J'ai ajouté le résultat dans le tableau, en version condensée : 0 critique / 62 hautes (56 système, 6 Python) pour l'étape 1.

Le résumé en bref

Origine	Nombre	Correction disponible ?	Que faire ?
Système Debian (util-linux, ncurses, sqlite, systemd…)	48	non (« affected »)	rien pour l'instant : on attend les correctifs Debian
Système Debian (glibc, openssl, zstd)	8	oui (« fixed »)	reconstruire sur une image de base plus récente
pyarrow 18.1.0	1	oui, en 23.0.1	monter la version dans requirements.txt
Outils de pip (msgpack, urllib3, setuptools)	5	oui	les retirer de l'image finale (étape 5)

Ce qu'il faut en retenir

On ne corrige pas toutes les failles, on les trie. 48 failles sur 62 n'ont pas encore de correctif : ni toi ni personne ne peut les corriger aujourd'hui. Ce qui compte, c'est de traiter celles qui en ont un.
La plupart concernent des outils dont ton job n'a pas besoin. util-linux, ncurses ou systemd ne servent pas à un script d'ingestion. Moins l'image contient de logiciels, moins elle a de failles. C'est l'argument derrière slim, et plus tard derrière les images « distroless ».
Une seule vraie action pour ton code : pyarrow. Le passage de 18.1.0 à 23.0.1 est une montée de version majeure, donc relance tes tests après, puis réingère tes données pour vérifier.



Passer à slim a supprimé 88 % des failles, dont toutes les critiques, sans corriger une seule ligne de code. La partie Python n'a quasiment pas bougé (7 → 6), puisque ce sont les mêmes paquets. Tout le gain vient du système : on a retiré les logiciels qui portaient les failles.

C'est la phrase clé de ton ADR : « Passer de python:3.13 à python:3.13-slim divise la taille de l'image par 3,4 et le nombre de vulnérabilités critiques et hautes par 8, en supprimant les 5 failles critiques. »

Il ne reste qu'une case vide pour l'étape 1 : le temps de rebuild. Ajoute une ligne de commentaire dans src/ingest.py, puis lance time docker build -t enedis-ingest:etape1 .. Ensuite, commite l'étape 1 :
C'est l'argument central de ton ADR : en passant à slim, tu ne corriges aucune faille, tu retires les logiciels qui les portent.


temps de rebuild
View build details: docker-desktop://dashboard/build/desktop-linux/desktop-linux/wcgb6pwhzfa34jyv1w53taz6s

What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape1 .  0.54s user 0.30s system 0% cpu 1:37.99 total

