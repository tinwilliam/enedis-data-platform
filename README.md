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
FROM python:3.13
COPY . /app
WORKDIR /app
RUN pip install -r requirements.txt
CMD ["python", "src/ingest.py"]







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
FROM python:3.13
COPY . /app
WORKDIR /app
RUN pip install -r requirements.txt
CMD ["python", "src/ingest.py"]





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



Tableau de mesures


Ordre de grandeur attendu : environ 1,2 Go à l'étape 0 et entre 350 et 450 Mo à la fin. pandas et pyarrow pèsent lourd à eux seuls. Si tu veux aller plus loin, essaie de remplacer pandas par polars ou pyarrow seul, et compare.


Critères de réussite et livrables
Le kata est terminé quand tu coches tout ceci :
[ ] L'image finale tourne en utilisateur non-root et écrit son Parquet dans le volume monté.
[ ] Un changement de code se reconstruit en moins de 5 secondes.
[ ] Un test cassé fait échouer le build.
[ ] Le job renvoie un code de sortie non nul en cas d'erreur.
[ ] Aucun secret ni fichier .env dans l'image.
[ ] Le tableau de mesures est rempli et recopié dans le README.
[ ] Un ADR court (docs/adr/0001-image-docker-ingestion.md) explique tes choix : image slim plutôt qu'alpine, multi-stage, configuration par variables d'environnement.
[ ] Un commit par étape, avec un message clair (feat(docker): build multi-stage avec tests).




Placer un ADR a la fin
(ARCHITECTURE DECISION RECORD, ADR)

ex . 
# ADR 0001 — Image Docker du job d'ingestion

## Contexte
Quel problème, quelles contraintes (taille, sécurité, temps de CI).

## Options envisagées
1. python:3.13 complet
2. python:3.13-alpine
3. python:3.13-slim en multi-stage

## Décision
Option retenue et pourquoi, chiffres à l'appui.

## Conséquences
Ce que ça facilite, ce que ça coûte, ce qu'il faudra revoir plus tard.

- Étape 2 — L'ordre des couches pour le cache

Remesure le rebuild après une modification de code : il doit passer de dizaines de secondes à 1-2 secondes.
À comprendre : on copie d'abord ce qui change rarement (les dépendances), puis ce qui change souvent (le code). C'est le réflexe numéro un, et il fait gagner des minutes à chaque exécution de CI.

FROM python:3.13-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY src/ ./src/
CMD ["python", "src/ingest.py"]


Trois changements par rapport à l'étape 1 :

requirements.txt est copié seul, avant le code. La couche pip install ne dépend plus que de ce fichier.
Seul src/ est copié ensuite, au lieu de tout le dossier. README, tests et pytest.ini ne servent pas à faire tourner le job. Les tests reviendront à l'étape 5, dans une étape de build séparée.
--no-cache-dir empêche pip de garder dans l'image une copie des paquets téléchargés : l'image s'allège un peu.

build et rebuild 


What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape2 .  0.58s user 0.33s system 0% cpu 1:53.24 total


What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape2 .  0.26s user 0.11s system 35% cpu 1.052 total

What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape2 .  0.29s user 0.13s system 8% cpu 5.163 total

Tes deux mesures montrent deux situations différentes :

1 seconde, quand rien n'a changé. Docker trouve toutes les couches en cache et ne reconstruit rien.
5 secondes, après une modification du code. Docker refait la couche COPY src/ et exporte l'image, mais il réutilise la couche pip install depuis le cache. C'est le vrai temps de rebuild, celui qui compte en développement et en CI.

Ton oubli t'a fait découvrir une nuance utile : pour mesurer un gain, il faut reproduire exactement le scénario à mesurer. Le résultat reste spectaculaire : 346 s → 98 s → 5 s, soit un build environ 20 fois plus rapide qu'à l'étape 1, qui ne dépend plus de ta connexion.

bash
docker images enedis-ingest --format "{{.Tag}} {{.Size}}"
docker image inspect enedis-ingest:etape2 --format '{{len .RootFS.Layers}}'

etape2 433MB
etape1 505MB
etape0 1.74GB


nombre de couches : 8
docker image inspect enedis-ingest:etape2 --format '{{len .RootFS.Layers}}'

Il ne manque pas : c'est volontaire. L'étape 6 du kata l'explique dans son paragraphe « À comprendre ».

Un HEALTHCHECK sert à vérifier régulièrement qu'un service qui tourne en continu répond encore, par exemple une API, un serveur web ou une base de données. Si la vérification échoue plusieurs fois de suite, Docker marque le conteneur comme unhealthy, et l'orchestrateur peut le redémarrer.

Ton job d'ingestion n'est pas un service, c'est un job batch : il démarre, travaille une minute, puis s'arrête. Rien ne tourne en continu qu'on pourrait interroger. Son état de santé, c'est son code de sortie :

0 : le job a réussi ;
autre chose (comme le sys.exit(1) de ton script quand il manque des lignes) : il a échoué.

C'est ce code qu'Airflow ou Kubernetes lisent pour décider de relancer le job ou d'envoyer une alerte. L'étape 6 te fera d'ailleurs vérifier qu'une erreur renvoie bien un code non nul.

Où tu utiliseras un vrai healthcheck : au kata 2. Avec docker compose, Postgres est un service qui tourne en continu. Tu lui ajouteras un healthcheck (pg_isready), et ton job d'ingestion attendra que Postgres soit prêt avant de démarrer, grâce à depends_on avec la condition service_healthy. Là, il aura toute son utilité.

À noter aussi : Kubernetes ignore l'instruction HEALTHCHECK des Dockerfile. Il a ses propres sondes (livenessProbe, readinessProbe), que tu verras dans le kata Kubernetes.

Savoir expliquer pourquoi une bonne pratique ne s'applique pas ici est exactement le genre de jugement qu'on attend en entretien. Ça mérite une ligne dans ton ADR.

une couche de plus qu'à l'étape 1, et c'est voulu. Le code et les dépendances sont maintenant copiés en deux fois (COPY requirements.txt, puis COPY src/) au lieu d'un seul COPY .. C'est précisément cette séparation qui permet au cache de fonctionner.

Plus de couches n'est donc pas forcément un défaut. Ce qui compte, c'est ce que chaque couche contient et à quelle fréquence elle change. Une bonne règle : ranger les couches de celle qui change le moins à celle qui change le plus. L'étape 2 en est l'illustration : une couche de plus, mais un rebuild 20 fois plus rapide.

vulnerabilités pour l'etape 2

docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:etape2 2>/dev/null | grep "Total:"


  La ligne de l'étape 2 est maintenant complète dans le tableau. Vulnérabilités : 0 critique / 62 hautes (56 système, 6 Python), exactement comme à l'étape 1.

C'était attendu : l'image de base (python:3.13-slim) et les paquets Python sont les mêmes. Changer l'ordre des couches accélère le build sans rien changer à ce que l'image contient.

Récapitulatif du kata à ce stade :

Étape	                    Taille	    Rebuild	    Nb de couches	    Critiques / hautes
0 — Naïf	                1 740 Mo	346 s	    10	                5 / 494
1 — slim + .dockerignore	505 Mo	    98 s	    7	                0 / 62
2 — Ordre des couches	    433 Mo	    5 s	        8	                0 / 62


Pour faire baisser ce chiffre de 62, deux leviers viendront plus tard :

Monter pyarrow de 18.1.0 à 23.0.1 dans requirements.txt corrigera une faille ; il faudra relancer les tests ensuite.
L'étape 5 (multi-stage) permettra de retirer de l'image finale des outils comme pip et setuptools, qui portent une partie des failles Python.

Les 56 failles système, elles, dépendent de Debian : on ne pourra les réduire qu'en reconstruisant sur une image de base plus récente, quand les correctifs seront publiés.


- Etape 3 : Ajout de variables d'environnement adatant python a la vie dasn un conteneur

le Dockerfile

FROM python:3.13-slim
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY src/ ./src/
CMD ["python", "src/ingest.py"]


Action/Role de chaque variable

PYTHONUNBUFFERED=1 : Python affiche ses sorties immédiatement au lieu de les garder en mémoire. C'est la plus importante des trois : sans elle, les logs d'un conteneur peuvent arriver en retard, ou se perdre si le conteneur s'arrête brutalement.
PYTHONDONTWRITEBYTECODE=1 : Python n'écrit pas de fichiers .pyc (le cache de code compilé). Ils ne servent à rien dans un conteneur jetable, et poseront problème à l'étape 4 : un utilisateur non-root n'aura pas le droit d'écrire dans /app.
PIP_DISABLE_PIP_VERSION_CHECK=1 : pip ne vérifie plus en ligne s'il existe une nouvelle version de lui-même. Un appel réseau inutile en moins, et un avertissement de moins dans les logs.

À comprendre : sans PYTHONUNBUFFERED, les logs peuvent arriver en retard ou se perdre si le conteneur s'arrête. En production, quand Airflow ou Kubernetes lit les logs du conteneur, c'est un vrai problème.

bash
time docker build -t enedis-ingest:etape3 .

Ce build réinstallera pip, même si tu n'as pas touché à requirements.txt. La ligne ENV est placée au-dessus de pip install : en ajoutant une couche à cet endroit, tu invalides le cache de toutes les couches suivantes. C'est acceptable ici, car ces variables ne changeront plus jamais. Tu paies ce coût une seule fois.

3. Voir l'effet de PYTHONUNBUFFERED
docker run --rm enedis-ingest:etape2 python -c "import time
for i in range(5): print(i); time.sleep(1)"

docker run --rm enedis-ingest:etape3 python -c "import time
for i in range(5): print(i); time.sleep(1)"

Avec l'étape 2, rien ne s'affiche pendant 5 secondes, puis les cinq chiffres arrivent d'un coup.
Avec l'étape 3, un chiffre s'affiche chaque seconde.

Imagine maintenant un job qui tourne une heure et plante à la 59e minute : avec l'étape 2, tu pourrais perdre tous les logs qui expliquent pourquoi.

docker images enedis-ingest --format "{{.Tag}} {{.Size}}"
docker image inspect enedis-ingest:etape3 --format '{{len .RootFS.Layers}}'
etape3 424MB
etape2 433MB
etape1 505MB
etape0 1.74GB


1. Le cache n'a pas été invalidé comme je l'avais annoncé.

Je t'avais dit qu'ajouter ENV en haut invaliderait toutes les couches suivantes. Tes logs montrent autre chose : WORKDIR et COPY requirements.txt sont restés en cache, et seul RUN pip install a été refait. Docker est plus fin que ce que je t'avais décrit : une variable d'environnement ne change rien à une copie de fichiers, mais elle peut changer le résultat d'une commande qui s'exécute. Docker refait donc seulement les RUN. La leçon reste la même (placer en haut ce qui change rarement), mais ma formulation était trop large.

2. La taille a baissé de 9 Mo alors que j'annonçais « rien ne bouge ».

L'explication la plus probable : PYTHONDONTWRITEBYTECODE était déjà active pendant le pip install. Pip n'a donc pas généré les fichiers .pyc de pandas, numpy et pyarrow, qui pèsent quelques Mo. C'est un effet de bord, pas le but de cette variable, mais il est réel.

verif

❯ docker run --rm enedis-ingest:etape2 sh -c "find / -name '*.pyc' 2>/dev/null | wc -l"
docker run --rm enedis-ingest:etape3 sh -c "find / -name '*.pyc' 2>/dev/null | wc -l"
2536
2054

Les deux hypothèses sont confirmées.

Les fichiers .pyc : l'image de l'étape 3 en contient 482 de moins. Ce sont ceux que pip aurait générés pour pandas, numpy, pyarrow et les autres paquets installés. Les 2 054 qui restent viennent de l'image de base : la bibliothèque standard de Python y est livrée déjà compilée, et PYTHONDONTWRITEBYTECODE n'y touche pas puisqu'elle ne joue qu'au moment de l'exécution.

PYTHONUNBUFFERED : tu as vu l'effet de tes propres yeux. Sans la variable, Python garde les sorties en mémoire et les envoie d'un coup à la fin. Avec, chaque ligne part immédiatement. Dans Airflow ou Kubernetes, qui lisent les logs du conteneur en direct, c'est la différence entre suivre un job en temps réel et ne rien voir jusqu'à sa fin, ou jusqu'à son plantage

3. Le rebuild reste à 2 secondes, avec un vrai changement de code : la ligne transferring context: 3.03kB montre que src/ avait bien changé. L'acquis de l'étape 2 est conservé.

Une question sur le test PYTHONUNBUFFERED. Ta copie d'écran montre les deux séries de chiffres, mais pas leur rythme d'apparition. Avec l'étape 2, les cinq chiffres sont-ils arrivés d'un coup au bout de 5 secondes ? Et avec l'étape 3, un par seconde ? C'est cette différence qu'il fallait observer.

- Etape 4 - utilisateur non-root


docker file

FROM python:3.13-slim
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
RUN useradd --create-home --uid 1000 app \
    && mkdir -p /data && chown app:app /data
COPY src/ ./src/
USER app
CMD ["python", "src/ingest.py"]


Pourquoi c'est important. Par défaut, ton job tourne en root dans le conteneur. Si quelqu'un exploitait une faille (dans pyarrow ou urllib3, par exemple), il aurait les pleins pouvoirs dans le conteneur, avec un point d'appui pour tenter d'atteindre la machine hôte. Beaucoup de clusters Kubernetes en entreprise refusent purement et simplement les conteneurs root. Vérifie d'abord la situation actuelle :

Vérifie avec docker run --rm enedis-ingest:etape4 whoami.  --> réponse : root
À comprendre : par défaut, le processus tourne en root dans le conteneur. En cas de faille, c'est une porte d'entrée vers l'hôte. Beaucoup de clusters Kubernetes en entreprise refusent purement et simplement les conteneurs root. Observe aussi ce qui se passe avec les droits du volume monté : c'est un piège classique.


Deux choix sont à remarquer :

La création de l'utilisateur vient après pip install. Tu appliques la leçon de l'étape 2 : en ajoutant cette couche après l'installation, tu ne touches pas au cache de pip install. Ton premier build devrait donc prendre quelques secondes, et non une minute et demie. Vérifie que pip install apparaît bien en CACHED.
Le code reste la propriété de root. L'utilisateur app peut lire et exécuter src/, mais pas le modifier. Seul /data lui appartient, car c'est le seul endroit où il a besoin d'écrire. C'est le principe du moindre privilège : chaque composant reçoit exactement les droits dont il a besoin, pas plus.


Build et verifications
bash

time docker build -t enedis-ingest:etape4 .

# Qui fait tourner le job ?
docker run --rm enedis-ingest:etape4 whoami

# L'utilisateur app peut-il modifier le code ? (il ne doit pas pouvoir)
docker run --rm enedis-ingest:etape4 touch /app/src/pirate.py

resultat :
What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape4 .  0.27s user 0.13s system 12% cpu 3.130 total
app
touch: cannot touch '/app/src/pirate.py': Permission denied


3. Le piège classique : écrire dans un dossier monté

Lance une vraie ingestion dans un dossier neuf :

docker run --rm \
  -e DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
  -v "$(pwd)/data-etape4:/data" \
  enedis-ingest:etape4

  Sur ton Mac, ça devrait fonctionner : Docker Desktop traduit automatiquement les droits entre ton utilisateur macOS et le conteneur. Mais sur un serveur Linux (un runner de CI, une instance EC2), le même docker run peut échouer avec une PermissionError. Le dossier monté y appartient à l'utilisateur de l'hôte, avec un autre identifiant numérique (UID) que l'utilisateur app du conteneur (1000). C'est pour ça qu'on fixe explicitement l'UID avec --uid 1000 : il est prévisible, et on peut aligner l'hôte dessus. Retiens-le pour la semaine AWS.

Pense à ajouter data-etape4/ à ton .gitignore.

4. Mesures

Rebuild (une ligne de commentaire dans src/ingest.py), taille et couches, comme d'habitude. Prédiction prudente cette fois : taille quasi identique, une couche de plus, rebuild de quelques secondes.

# rebuild, taille nombre de couches et vulnerabilites
time docker build -t enedis-ingest:etape4 .

docker images enedis-ingest --format "{{.Tag}} {{.Size}}"
docker image inspect enedis-ingest:etape4 --format '{{len .RootFS.Layers}}'

docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:etape4 2>/dev/null | grep "Total:"

424 Mo, 3 s de rebuild, 9 couches, 0 critique / 62 hautes, utilisateur app.

Ce que tes résultats montrent :

Le premier build a pris 3 secondes, au lieu d'une minute et demie à l'étape 3. En plaçant la création de l'utilisateur après pip install, tu as gardé le cache intact. Tu as appliqué la leçon de l'étape 2 sans même y penser.
whoami répond app : le job ne tourne plus en root.
Permission denied sur le touch : même si un attaquant prenait le contrôle du job, il ne pourrait pas modifier le code. Seul /data lui est accessible en écriture.
L'ingestion complète fonctionne dans le dossier monté, sur ton Mac. Sur un serveur Linux, c'est là qu'il faudra faire attention à l'UID.
Taille et vulnérabilités inchangées : on a modifié les droits, pas le contenu. La couche supplémentaire (9 au lieu de 8) correspond au RUN useradd, et elle ne pèse presque rien.

Etape 5 : le build multi-stage avec tests.

Le principe. Un Dockerfile multi-stage contient plusieurs FROM. La première étape (builder) installe tout, y compris pytest, et lance les tests. La seconde (runtime) repart d'une image propre et ne récupère que le strict nécessaire. Les outils de build et de test ne finissent jamais dans l'image de production, et si un test échoue, aucune image n'est produite.

À comprendre : le multi-stage sépare ce qui sert à construire de ce qui sert à exécuter. Ici, il gagne surtout en propreté ; avec des dépendances à compiler (gcc, headers), le gain de taille devient énorme.



- 1. le Dockerfile

# ---------- Étape 1 : build et tests ----------
FROM python:3.13-slim AS builder
ENV PYTHONDONTWRITEBYTECODE=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
RUN pip install --no-cache-dir pytest
COPY pytest.ini .
COPY src/ ./src/
COPY tests/ ./tests/
RUN pytest -q

# ---------- Étape 2 : image d'exécution ----------
FROM python:3.13-slim AS runtime
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/opt/venv/bin:$PATH"
RUN useradd --create-home --uid 1000 app \
    && mkdir -p /data && chown app:app /data
COPY --from=builder /opt/venv /opt/venv
WORKDIR /app
COPY src/ ./src/
USER app
CMD ["python", "src/ingest.py"]


Les points clés :

Un environnement virtuel dans /opt/venv. Toutes les dépendances sont rangées dans un seul dossier, que la ligne COPY --from=builder transfère d'un bloc vers l'image finale. pytest est installé dans le builder mais après les dépendances : il reste en cache, et un changement de code ne relance que les tests.
RUN pytest -q est le contrôle avant livraison. Si cette ligne échoue, Docker s'arrête : l'étape runtime n'est jamais construite.
L'étape runtime reprend les acquis des étapes 3 et 4 (variables Python, utilisateur app, code appartenant à root), mais ne contient ni pytest, ni les tests, ni pytest.ini.


2. Premier build, avec les logs complets

time docker build --progress=plain -t enedis-ingest:etape5 .

--progress=plain affiche la sortie de chaque commande : tu dois voir passer 2 passed. Ce premier build réinstallera les dépendances dans le venv, ce qui prendra une minute ou deux.

3. Le test qui compte : casser un test

Dans tests/test_ingest.py, remplace "mon-jeu" par "autre-chose" dans la première assertion, puis :

docker build -t enedis-ingest:etape5-casse .

Le build doit échouer sur RUN pytest -q, avec 1 failed. 
Vérifie ensuite que l'image n'a pas été créée :

docker images enedis-ingest --format "{{.Tag}}"
etape5
etape4
etape3
etape2
etape1
etape0
etape5-casse ne doit pas apparaître. 

Annule ta modification du test.

- 4. Vérifier que l'image finale est propre

# pytest ne doit pas être dans l'image finale
docker run --rm enedis-ingest:etape5 python -c "import pytest"

# /app ne doit contenir que src/
docker run --rm enedis-ingest:etape5 ls -la /app

# Le job fonctionne toujours
docker run --rm \
  -e DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
  -v "$(pwd)/data-etape4:/data" \
  enedis-ingest:etape5

  total 12
drwxr-xr-x 1 root root 4096 Dec 12 12:16 .
drwxr-xr-x 1 root root 4096 Dec 12 12:27 ..
drwxr-xr-x 3 root root 4096 Dec 12 12:03 src
INFO:ingest:Version 2026-10-13T12:26:40.858Z déjà ingérée : rien à faire


5. Mesures

Rebuild après une modification de code, taille, couches et scan Trivy. Prédiction prudente : la taille devrait rester proche de 424 Mo. Côté vulnérabilités, il ne faut probablement pas espérer de gain : pip est toujours présent dans l'image de base, et il porte une partie des failles Python.

Envoie-moi tes résultats, y compris le message d'échec du build cassé.

time docker build -t enedis-ingest:etape4 .

docker images enedis-ingest --format "{{.Tag}} {{.Size}}"
docker image inspect enedis-ingest:etape5 --format '{{len .RootFS.Layers}}'

docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:etape5 2>/dev/null | grep "Total:"

resultats
  What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape4 .  0.25s user 0.10s system 13% cpu 2.571 total
etape4 448MB
etape5 448MB
etape3 424MB
etape2 433MB
etape1 505MB
etape0 1.74GB
8
Total: 56 (HIGH: 56, CRITICAL: 0)
Total: 6 (HIGH: 6, CRITICAL: 0)


Le cœur de l'étape fonctionne : 2 passed au build normal, et avec le test cassé, le build s'arrête net sur RUN pytest -q avec 1 failed, 1 passed. Ta liste d'images le confirme : etape5-casse n'existe pas. Un test qui échoue empêche bien de produire une image.

Mais tes résultats révèlent aussi une erreur dans le Dockerfile que je t'ai donné.

Indice 1 : le test import pytest n'a rien affiché. Il aurait dû échouer avec ModuleNotFoundError. S'il est resté silencieux, c'est que l'import a réussi : pytest est présent dans l'image finale.

Indice 2 : l'image pèse 448 Mo, contre 424 à l'étape 4, alors qu'elle était censée être plus propre.

L'explication : dans le builder, j'ai installé pytest dans le même venv que les dépendances (/opt/venv). Puis la ligne COPY --from=builder /opt/venv a copié ce venv entier dans l'image finale, pytest compris. Le multi-stage n'a donc servi à rien pour pytest. C'est une erreur fréquente, et tu l'as détectée grâce à la vérification.

correction du dockerfile : La correction : trois étapes au lieu de deux
==>
dockerfile

# ---------- Étape 1 : dépendances de production ----------
FROM python:3.13-slim AS deps
ENV PYTHONDONTWRITEBYTECODE=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# ---------- Étape 2 : tests (part de deps, ajoute pytest) ----------
FROM deps AS test
RUN pip install --no-cache-dir pytest
COPY pytest.ini .
COPY src/ ./src/
COPY tests/ ./tests/
RUN pytest -q && touch /tests-passed

# ---------- Étape 3 : image d'exécution ----------
FROM python:3.13-slim AS runtime
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/opt/venv/bin:$PATH"
RUN useradd --create-home --uid 1000 app \
    && mkdir -p /data && chown app:app /data
COPY --from=test /tests-passed /tmp/tests-passed
COPY --from=deps /opt/venv /opt/venv
WORKDIR /app
COPY src/ ./src/
USER app
CMD ["python", "src/ingest.py"]

Ce qui change :

Le venv de production est construit dans deps et n'est jamais touché par pytest. L'étape test part d'une copie de deps et y ajoute pytest, mais c'est le venv de deps que l'image finale récupère.
La ligne COPY --from=test /tests-passed force les tests. Docker est malin : il ne construit pas une étape dont l'image finale ne dépend pas. Sans cette ligne, l'étape test serait purement et simplement ignorée et les tests ne tourneraient jamais. Le fichier vide /tests-passed n'est créé que si pytest réussit, et l'image finale en a besoin : impossible donc de produire une image sans que les tests passent.

Une autre remarque : tu as reconstruit sous le tag etape4. Ta commande de mesure était docker build -t enedis-ingest:etape4 .. Le tag etape4 pointe donc maintenant vers l'image de l'étape 5, d'où ses 448 Mo. Ce n'est pas grave : les mesures de l'étape 4 sont déjà dans le tableau, et le tag Git etape-4 permet de reconstruire l'image d'origine si besoin.


À refaire avec le Dockerfile corrigé

 # Build
time docker build --progress=plain -t enedis-ingest:etape5 .

# Vérification clé : doit maintenant échouer avec ModuleNotFoundError
docker run --rm enedis-ingest:etape5 python -c "import pytest"
What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build --progress=plain -t enedis-ingest:etape5 .  0.32s user 0.15s system 1% cpu 35.796 total
Traceback (most recent call last):
  File "<string>", line 1, in <module>
    import pytest
ModuleNotFoundError: No module named 'pytest'

# Rebuild après une ligne de commentaire dans src/ingest.py
time docker build -t enedis-ingest:etape5 .
What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build -t enedis-ingest:etape5 .  0.25s user 0.10s system 15% cpu 2.221 total

# Mesures
docker images enedis-ingest --format "{{.Tag}} {{.Size}}"
docker image inspect enedis-ingest:etape5 --format '{{len .RootFS.Layers}}'
etape5 435MB
etape4 448MB
etape3 424MB
etape2 433MB
etape1 505MB
etape0 1.74GB
9

ModuleNotFoundError: No module named 'pytest' : cette fois, pytest n'est plus dans l'image finale. La correction fonctionne.
13 Mo de moins qu'avec la version boguée (435 contre 448) : c'est le poids de pytest et de ses dépendances.
11 Mo de plus qu'à l'étape 4 (435 contre 424) : c'est le pip que contient le venv, en plus de celui de l'image de base. On pourrait s'en débarrasser en créant le venv sans pip (python -m venv --without-pip), puis en installant les paquets avec le pip de l'image de base (pip --python /opt/venv/bin/python install ...). C'est un bon bonus si tu veux aller plus loin.
Le rebuild reste à 2 secondes, tests compris. Un changement de code relance pytest à chaque build, mais les tests ne prennent qu'une fraction de seconde. Tu as maintenant un contrôle avant livraison qui ne coûte presque rien.


Il reste deux vérifications à refaire avec le Dockerfile corrigé :

Le build cassé : remplace de nouveau "mon-jeu" par "autre-chose" dans le test, lance docker build -t enedis-ingest:etape5-casse ., et vérifie qu'il échoue toujours. Sans ce contrôle, rien ne prouve que la ligne COPY --from=test force bien les tests. Annule ensuite la modification.
Le scan Trivy sur enedis-ingest:etape5, pour la dernière colonne. Le scan d'avant portait sur l'image boguée, il ne compte pas.


docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:etape5 2>/dev/null | grep "Total:"


Le build cassé échoue toujours, cette fois sur pytest -q && touch /tests-passed. La ligne COPY --from=test force bien l'exécution des tests : impossible de produire une image si un test échoue.
Les vulnérabilités restent à 0 critique / 62 hautes. Comme prévu, le multi-stage n'a rien changé de ce côté : les 6 failles Python viennent surtout de pip, présent dans l'image de base, et de pyarrow 18.1.0.

L'étape 5 est la seule où la taille augmente un peu. Ce n'est pas un problème : elle apporte une garantie (aucune image sans tests réussis) qui vaut bien 11 Mo. C'est un compromis typique à expliquer dans l'ADR.


Étape 6 — Prête pour la production
• Épingle la version de l'image de base (python:3.13.12-slim, ou mieux par digest @sha256:...) : un build d'aujourd'hui et un build dans 6 mois doivent donner la même chose.
• Ajoute des labels OCI : org.opencontainers.image.source, version, revision (le commit Git).
• Aucun secret dans l'image : vérifie avec docker history --no-trunc qu'aucun token n'apparaît. Les secrets arrivent au lancement (-e, --env-file, puis plus tard AWS Secrets Manager ou un Secret Kubernetes).
• Scanne les vulnérabilités avec docker scout cves enedis-ingest:etape6 ou trivy image enedis-ingest:etape6.
• Codes de sortie : provoque une erreur (mauvais DATASET_ID) et vérifie que echo $? renvoie autre chose que 0. C'est ce code qu'Airflow ou Kubernetes lit pour savoir si le job a réussi.
À comprendre : pourquoi pas de HEALTHCHECK ici ? Parce que c'est un job batch qui démarre, travaille et s'arrête. Le healthcheck sert aux services qui tournent en continu (une API, un serveur Airflow). Savoir dire quand une bonne pratique ne s'applique pas, c'est exactement le jugement que tu veux montrer.


On commence par celui qui touche au code, pour pouvoir tout tester d'un coup ensuite.

1. Monter pyarrow (dans ton venv local d'abord)
Dans requirements.txt, remplace pyarrow==18.1.0 par pyarrow==23.0.1. Puis, avant de toucher à Docker, vérifie en local que rien ne casse :
bash
source .venv/bin/activate
pip install -r requirements.txt
pytest -q
DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
OUTPUT_DIR=./data-etape6 \
python src/ingest.py

C'est une montée de version majeure (18 → 23) : les tests et une vraie ingestion dans un dossier neuf sont le minimum avant de l'accepter. 
Ajout de data-etape6/ au .gitignore.

Changement du Dockerfile final

# Image de base épinglée par digest : un build d'aujourd'hui = un build dans 6 mois
ARG PYTHON_IMAGE=python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7

# ---------- Étape 1 : dépendances de production ----------
FROM ${PYTHON_IMAGE} AS deps
ENV PYTHONDONTWRITEBYTECODE=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# ---------- Étape 2 : tests ----------
FROM deps AS test
RUN pip install --no-cache-dir pytest
COPY pytest.ini .
COPY src/ ./src/
COPY tests/ ./tests/
RUN pytest -q && touch /tests-passed

# ---------- Étape 3 : image d'exécution ----------
FROM ${PYTHON_IMAGE} AS runtime
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/opt/venv/bin:$PATH"
RUN useradd --create-home --uid 1000 app \
    && mkdir -p /data && chown app:app /data
COPY --from=test /tests-passed /tmp/tests-passed
COPY --from=deps /opt/venv /opt/venv
WORKDIR /app
COPY src/ ./src/
USER app

# Métadonnées OCI, en dernier pour ne pas casser le cache
ARG VERSION=dev
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="enedis-ingest" \
      org.opencontainers.image.description="Ingestion des données open data Enedis vers la couche bronze" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}"

CMD ["python", "src/ingest.py"]


Les nouveautés :

ARG PYTHON_IMAGE avec un digest @sha256:. Le tag 3.13-slim est mobile : Docker Hub le fait pointer vers une nouvelle image à chaque mise à jour. Le digest, lui, désigne une image précise et immuable. C'est celui que Docker a affiché dans tes logs de build. L'ARG évite de le répéter dans les deux FROM.
Le revers de la médaille : tu ne reçois plus automatiquement les correctifs de sécurité de Debian. Il faudra mettre ce digest à jour régulièrement, à la main ou avec un outil comme Dependabot ou Renovate. C'est un vrai compromis, à noter dans ton ADR : reproductibilité contre mises à jour automatiques.
Les LABEL OCI décrivent l'image : version et commit Git d'origine. En production, n'importe qui peut savoir d'où vient une image avec docker inspect. Ils sont placés à la fin, car le commit change à chaque build : plus haut, ils invalideraient le cache de toutes les couches suivantes.

3. Build avec les métadonnées
time docker build \
  --build-arg VERSION=0.6.0 \
  --build-arg GIT_SHA=$(git rev-parse --short HEAD) \
  -t enedis-ingest:etape6 .

docker inspect enedis-ingest:etape6 --format '{{json .Config.Labels}}' | python3 -m json.tool

4. Aucun secret dans l'image

docker history --no-trunc enedis-ingest:etape6 | grep -iE "key|token|secret|password"
docker inspect enedis-ingest:etape6 --format '{{.Config.Env}}'


Tout se passe bien. La montée de version de pyarrow fonctionne en local, et les quatre labels apparaissent bien, avec le commit 7632087. N'importe qui pourra désormais retrouver de quelle version du code provient l'image.

Le contrôle des secrets : c'est une fausse alerte, et c'est instructif

La recherche a trouvé deux lignes, mais aucune n'est un secret :

GPG_KEY=7169605F... est l'empreinte de la clé publique du responsable des versions de Python. L'image de base s'en sert pour vérifier que le Python téléchargé n'a pas été falsifié. Une clé publique est faite pour être partagée : ce n'est pas un secret.
La longue ligne RUN contient le mot --recv-keys, la commande qui télécharge cette même clé publique.

Toutes deux viennent de l'image de base officielle, pas de ton Dockerfile. La leçon : un simple grep produit des faux positifs. En pratique, on utilise un outil dédié qui reconnaît les vrais formats de secrets (clés AWS, tokens GitHub…). Trivy en propose un :

docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --scanners secret enedis-ingest:etape6

  Un détail intéressant dans les variables : PYTHON_VERSION=3.13.18

Le Python de ton image est en #3.13.18, alors que ton Mac est en 3.13.12. Ce n'est pas grave : entre deux versions correctives (le dernier chiffre), il n'y a que des corrections de bugs et de sécurité, pas de changement de comportement. Mais c'est exactement le genre d'écart que le digest fige désormais. Ton image restera en 3.13.18 tant que tu ne mettras pas le digest à jour. Pense aussi à corriger dans le kata la version indiquée à l'étape 6 (python:3.13.12-slim), qui ne correspond pas à l'image réelle.

5. Des codes de sortie fiables

bash
# Jeu de données inexistant : l'API renvoie une erreur
docker run --rm -e DATASET_ID=jeu-qui-n-existe-pas enedis-ingest:etape6
echo "Code de sortie : $?"

# DATASET_ID manquant
docker run --rm enedis-ingest:etape6
echo "Code de sortie : $?"

Traceback (most recent call last):
  File "/app/src/ingest.py", line 77, in <module>
    main()
    ~~~~^^
  File "/app/src/ingest.py", line 53, in main
    version = get_metadata(session, DATASET_ID)["finalizedAt"]
              ~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^
  File "/app/src/ingest.py", line 23, in get_metadata
    resp.raise_for_status()
    ~~~~~~~~~~~~~~~~~~~~~^^
  File "/opt/venv/lib/python3.13/site-packages/requests/models.py", line 1024, in raise_for_status
    raise HTTPError(http_error_msg, response=self)
requests.exceptions.HTTPError: 404 Client Error: Not Found for url: https://opendata.enedis.fr/data-fair/api/v1/datasets/jeu-qui-n-existe-pas
Code de sortie : 1
Traceback (most recent call last):
  File "/app/src/ingest.py", line 14, in <module>
    DATASET_ID = os.environ["DATASET_ID"]          # obligatoire : échoue tôt si absent
                 ~~~~~~~~~~^^^^^^^^^^^^^^
  File "<frozen os>", line 717, in __getitem__
KeyError: 'DATASET_ID'
Code de sortie : 1

Les deux doivent afficher une erreur et un code différent de 0. C'est ce que lira Airflow pour savoir que le job a échoué.

6. Mesures

Rebuild, taille, couches, et surtout le scan Trivy : avec pyarrow 23.0.1, la partie Python devrait passer de 6 à 5 failles hautes.

docker images enedis-ingest --format "{{.Tag}} {{.Size}}"
docker image inspect enedis-ingest:etape6 --format '{{len .RootFS.Layers}}'
etape6 449MB
etape5 435MB
etape4 448MB
etape3 424MB
etape2 433MB
etape1 505MB
etape0 1.74GB
9

docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:etape6 2>/dev/null | grep "Total:"

  Total: 56 (HIGH: 56, CRITICAL: 0)
Total: 5 (HIGH: 5, CRITICAL: 0)

449 Mo, 9 couches, 0 critique / 61 hautes (56 système, 5 Python). J'ai aussi corrigé dans le kata la version de Python indiquée à l'étape 6, qui est maintenant python:3.13.18-slim.

Codes de sortie : les deux cas fonctionnent. Le jeu de données inexistant provoque une erreur 404, et la variable manquante une KeyError. Dans les deux cas, le code de sortie est 1 : Airflow ou Kubernetes sauront que le job a échoué. Tu remarqueras que la variable manquante fait échouer le job dès le démarrage, avant le moindre appel réseau. C'est le principe « échouer tôt » : on détecte une mauvaise configuration le plus vite possible.

Une piste d'amélioration pour plus tard : ces erreurs remontent sous forme de traceback Python complet. En production, on préfère souvent attraper l'erreur dans main() et écrire un message de log clair (« Jeu de données introuvable : jeu-qui-n-existe-pas »), tout en sortant avec le code 1. Les logs sont plus lisibles, et le résultat pour l'orchestrateur est le même.

La montée de pyarrow a fonctionné : la partie Python passe de 6 à 5 failles hautes. C'est la première faille du kata corrigée par une action sur ton code et non par un changement d'image de base.

Elle a un coût, en revanche : 14 Mo de plus (449 contre 435). La version 23 de pyarrow est plus lourde que la 18. Encore un compromis à noter dans ton ADR : une faille corrigée contre 14 Mo, un choix évident pour une faille de sécurité.

Il me manque un seul chiffre : le temps de rebuild. Ajoute une ligne de commentaire dans src/ingest.py, puis :

time docker build \
  --build-arg VERSION=0.6.0 \
  --build-arg GIT_SHA=$(git rev-parse --short HEAD) \
  -t enedis-ingest:etape6 .

  What's next:
    View a summary of image vulnerabilities and recommendations → docker scout quickview 
docker build --build-arg VERSION=0.6.0 --build-arg  -t enedis-ingest:etape6 .  0.29s user 0.13s system 16% cpu 2.605 total


Étape	                    Taille	    Rebuild	        Couches	    Critiques / hautes
0 — Naïf	                1 740 Mo	346 s	        10	        5 / 494
1 — slim + .dockerignore	505 Mo	    98 s	        7	        0 / 62
2 — Ordre des couches	    433 Mo	    5 s	            8	        0 / 62
3 — Variables Python	    424 Mo	    2 s	            8	        0 / 62
4 — Non-root	            424 Mo	    3 s	            9	        0 / 62
5 — Multi-stage + tests	    435 Mo	    2 s	            9	        0 / 62
6 — Production	            449 Mo	    3 s	            9	        0 / 61

Entre l'étape 0 et l'étape 6 : une image 4 fois plus légère, un rebuild 115 fois plus rapide, aucune faille critique (contre 5) et 8 fois moins de failles hautes. Et surtout, l'image a acquis des garanties qui ne se voient pas dans les chiffres : un utilisateur sans privilèges, des tests obligatoires avant toute image, une base figée et traçable, et des codes de sortie fiables.