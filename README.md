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
- Ecrire le test pytest
- scripts test dans repertoire tests 

Bash
pytest -q puis faire un 2e commit