# Kata Docker n°1 — Le Dockerfile qui s'améliore

Journal détaillé pour refaire le kata : partir d'un Dockerfile naïf et l'améliorer en 6 étapes, en **mesurant l'effet de chaque changement**. Chaque étape correspond à un tag Git (`etape-0` à `etape-6`) ; `git show etape-2:Dockerfile` affiche le Dockerfile d'une étape donnée.

Durée : 2 à 3 séances. Les choix sont justifiés dans [l'ADR 0001](adr/0001-image-docker-ingestion.md).

## Sommaire

- [Préparation](#préparation)
- [Commandes de mesure](#commandes-de-mesure)
- [Étape 0 — Dockerfile naïf](#étape-0--dockerfile-naïf)
- [Étape 1 — Image slim et .dockerignore](#étape-1--image-slim-et-dockerignore)
- [Étape 2 — L'ordre des couches](#étape-2--lordre-des-couches)
- [Étape 3 — Variables d'environnement Python](#étape-3--variables-denvironnement-python)
- [Étape 4 — Utilisateur non-root](#étape-4--utilisateur-non-root)
- [Étape 5 — Build multi-stage avec tests](#étape-5--build-multi-stage-avec-tests)
- [Étape 6 — Prête pour la production](#étape-6--prête-pour-la-production)
- [Pièges rencontrés](#pièges-rencontrés)
- [Questions d'entretien](#questions-dentretien)

## Préparation

Avant de toucher à Docker, le script doit tourner en local et être testé. On ne débogue jamais deux choses à la fois.

**1. `.gitignore`, avant tout `git add`** (avec un retour à la ligne final, voir [Pièges](#pièges-rencontrés)) :

```text
.venv/
data/
data-*/
__pycache__/
*.pyc
.env
.pytest_cache/
```

**2. venv, dépendances et double lancement :**

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt pytest

DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
OUTPUT_DIR=./data/bronze \
python src/ingest.py      # 1er lancement : 9 168 lignes écrites
                          # 2e lancement : « Version … déjà ingérée »
```

**3. Tests unitaires.** `pytest.ini` à la racine (`[pytest]` puis `pythonpath = src`), tests dans `tests/test_ingest.py`. Vérifier qu'un test peut échouer : modifier une valeur attendue, constater `1 failed`, annuler.

```bash
pytest -q        # 2 passed
```

**4. Premier commit**, après `git init`, `git branch -m main` et un `git status` propre (ni `.venv/` ni `data/`).

## Commandes de mesure

À chaque étape : modifier, reconstruire, mesurer, commiter.

```bash
# Build et temps de rebuild (relancer après avoir modifié UNE ligne de src/ingest.py)
time docker build -t enedis-ingest:etapeN .

# Taille
docker images enedis-ingest --format "{{.Tag}} {{.Size}}"

# Nombre de couches et poids de chacune
docker image inspect enedis-ingest:etapeN --format '{{len .RootFS.Layers}}'
docker history enedis-ingest:etapeN

# Contenu de /app
docker run --rm enedis-ingest:etapeN ls -la /app

# Vulnérabilités (Trivy en conteneur : aucune installation, aucun compte)
docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --severity CRITICAL,HIGH enedis-ingest:etapeN 2>/dev/null | grep "Total:"

# Exécution
docker run --rm \
  -e DATASET_ID=consommation-electrique-par-secteur-dactivite-region \
  -v "$(pwd)/data-docker:/data" \
  enedis-ingest:etapeN

# Commit
git add . && git commit -m "feat(docker): etape N - ..." && git tag etape-N
```

Repères de lecture :

- **Le premier build d'une étape n'est pas le rebuild.** Il télécharge souvent une image ou des paquets. Seul le temps après modification d'une ligne de code compte.
- **`0-1% cpu` dans la sortie de `time`** signifie que la machine attendait le réseau.
- **`$(pwd)`** est remplacé par le chemin absolu du dossier courant, que `-v` exige. Lancer les commandes depuis `ingestion/`.
- **Trivy affiche deux lignes `Total:`** : système (Debian) puis paquets Python.

## Étape 0 — Dockerfile naïf

```dockerfile
FROM python:3.13
COPY . /app
WORKDIR /app
RUN pip install -r requirements.txt
CMD ["python", "src/ingest.py"]
```

**Résultat :** 1 740 Mo · rebuild 346 s · 10 couches · 5 critiques / 494 hautes.

**À retenir :**

- **Chaque instruction crée une couche, et quand une couche change, toutes les suivantes sont reconstruites.** `COPY . /app` change dès qu'un fichier du projet change, donc `pip install` est rejoué : près de 6 minutes pour une ligne de commentaire.
- **`COPY .` embarque tout** : `ls -la /app` montre `.venv/` (249 Mo, compilé pour macOS, inutilisable sous Linux), `.git/`, les données et `.pytest_cache/`.
- **Docker ne lit pas le `.gitignore`.** La ligne `transferring context: 2B` du build signale un `.dockerignore` absent.

## Étape 1 — Image slim et .dockerignore

Changement : `FROM python:3.13-slim`, et un `.dockerignore` :

```text
.git/
.venv/
data/
data-*/
__pycache__/
*.pyc
.pytest_cache/
.env
.gitignore
.dockerignore
```

**Résultat :** 505 Mo · rebuild 98 s · 7 couches · 0 critique / 62 hautes.

**À retenir :**

- **`slim` divise la taille par 3,4 et les failles par 8, et supprime toutes les critiques.** On n'a corrigé aucune faille : on a retiré les logiciels qui les portaient (en-têtes du noyau, client SSH, client MariaDB, wget, Perl).
- **Trier les failles plutôt que vouloir toutes les corriger.** Sur 62 : 48 sans correctif disponible (`affected`), 8 corrigées dans une base Debian plus récente, 1 dans pyarrow, 5 dans les outils de pip.
- **Pourquoi pas `alpine` (non mesuré) :** sa bibliothèque C (musl) risque d'imposer la compilation de paquets comme pyarrow.
- **Le rebuild reste lent** : l'ordre des couches n'a pas changé. L'amélioration de 346 à 98 s vient surtout du réseau.

## Étape 2 — L'ordre des couches

```dockerfile
FROM python:3.13-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY src/ ./src/
CMD ["python", "src/ingest.py"]
```

**Résultat :** 433 Mo · rebuild 5 s · 8 couches · 0 / 62.

**À retenir :**

- **Copier d'abord ce qui change rarement (les dépendances), puis ce qui change souvent (le code).** Un changement de code ne touche plus la couche `pip install`, marquée `CACHED` dans les logs. C'est le gain le plus important du kata.
- **Le build ne dépend plus du réseau** : CPU à 35 % au lieu de 0-1 %.
- **Plus de couches n'est pas un défaut** : on range les couches de la plus stable à la plus changeante.
- **`--no-cache-dir`** évite de garder dans l'image les paquets téléchargés par pip (-72 Mo).
- **Contre-épreuve** : modifier `requirements.txt` relance bien `pip install`.
- **Mesurer le bon scénario** : sans modification, le build prend 1 s (tout en cache) ; avec une modification du code, 5 s.

## Étape 3 — Variables d'environnement Python

Ajout après le `FROM` :

```dockerfile
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
```

**Résultat :** 424 Mo · rebuild 2 s · 8 couches · 0 / 62.

**À retenir :**

- **`PYTHONUNBUFFERED`** envoie les sorties immédiatement. Vérifié avec un script qui affiche un chiffre par seconde : sans la variable, les 5 chiffres arrivent d'un coup à la fin ; avec, un par seconde. Indispensable pour lire les logs en direct depuis Airflow ou Kubernetes.
- **`PYTHONDONTWRITEBYTECODE`** empêche l'écriture des `.pyc`. Effet de bord mesuré : 482 fichiers `.pyc` en moins (2 536 → 2 054) et -9 Mo, car la variable était active pendant `pip install`.
- **Une `ENV` ne refait que les `RUN` qui la suivent** : `WORKDIR` et `COPY` restent en cache, mais `pip install` est rejoué une fois.

## Étape 4 — Utilisateur non-root

Ajout après `pip install`, et `USER` avant le `CMD` :

```dockerfile
RUN useradd --create-home --uid 1000 app \
    && mkdir -p /data && chown app:app /data
COPY src/ ./src/
USER app
```

**Résultat :** 424 Mo · rebuild 3 s · 9 couches · 0 / 62.

**Vérifications :**

```bash
docker run --rm enedis-ingest:etape4 whoami                      # app
docker run --rm enedis-ingest:etape4 touch /app/src/pirate.py    # Permission denied
```

**À retenir :**

- **Par défaut, un conteneur tourne en root.** Une faille exploitée donnerait les pleins pouvoirs dans le conteneur. Beaucoup de clusters Kubernetes refusent les conteneurs root.
- **Moindre privilège** : le code reste propriété de root, en lecture seule pour `app`, qui n'écrit que dans `/data`.
- **Créer l'utilisateur après `pip install`** garde le cache intact : premier build de l'étape en 3 s.
- **Piège des volumes** : sur macOS, Docker Desktop traduit les droits. Sur un hôte Linux (CI, EC2), le dossier monté doit être accessible en écriture à l'UID 1000, sinon `PermissionError`. D'où un UID fixé explicitement.

## Étape 5 — Build multi-stage avec tests

```dockerfile
# ---------- Dépendances de production ----------
FROM python:3.13-slim AS deps
ENV PYTHONDONTWRITEBYTECODE=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# ---------- Tests (part de deps, ajoute pytest) ----------
FROM deps AS test
RUN pip install --no-cache-dir pytest
COPY pytest.ini .
COPY src/ ./src/
COPY tests/ ./tests/
RUN pytest -q && touch /tests-passed

# ---------- Image d'exécution ----------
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
```

**Résultat :** 435 Mo · rebuild 2 s (tests compris) · 9 couches · 0 / 62.

**Vérifications :**

```bash
docker build --progress=plain -t enedis-ingest:etape5 .           # « 2 passed » visible
docker run --rm enedis-ingest:etape5 python -c "import pytest"    # ModuleNotFoundError
# Test cassé volontairement → le build échoue sur « pytest -q », aucune image créée
```

**À retenir :**

- **Le multi-stage sépare construire de exécuter** : les outils de test ne finissent jamais dans l'image de production.
- **Un test qui échoue empêche de produire une image** : c'est le contrôle avant livraison.
- **Trois étapes, pas deux.** Une première version installait pytest dans le même venv que les dépendances, puis copiait ce venv dans l'image finale : pytest s'y retrouvait (+13 Mo). Le test `import pytest` l'a révélé.
- **`COPY --from=test /tests-passed` force les tests** : BuildKit ignore une étape dont l'image finale ne dépend pas.
- **Coût accepté : +11 Mo**, le pip contenu dans le venv. Piste : `python -m venv --without-pip`, puis `pip --python /opt/venv/bin/python install …`.

## Étape 6 — Prête pour la production

Changements par rapport à l'étape 5 :

```dockerfile
# En tête : base figée par digest, réutilisée par les deux FROM
ARG PYTHON_IMAGE=python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7
FROM ${PYTHON_IMAGE} AS deps
# ...
FROM ${PYTHON_IMAGE} AS runtime
# ...

# Juste avant le CMD : métadonnées OCI, en dernier pour ne pas casser le cache
ARG VERSION=dev
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="enedis-ingest" \
      org.opencontainers.image.description="Ingestion des données open data Enedis vers la couche bronze" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}"
```

Et dans `requirements.txt` : `pyarrow==23.0.1` (au lieu de 18.1.0), validé d'abord en local (tests et ingestion complète).

```bash
docker build \
  --build-arg VERSION=0.6.0 \
  --build-arg GIT_SHA=$(git rev-parse --short HEAD) \
  -t enedis-ingest:etape6 .
```

**Résultat :** 449 Mo · rebuild 3 s · 9 couches · 0 critique / 61 hautes.

**Vérifications :**

```bash
# Métadonnées
docker inspect enedis-ingest:etape6 --format '{{json .Config.Labels}}' | python3 -m json.tool

# Secrets : utiliser un scanner dédié (un grep donne des faux positifs)
docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v trivy-cache:/root/.cache/ \
  aquasec/trivy:latest image --scanners secret enedis-ingest:etape6

# Codes de sortie : les deux doivent renvoyer 1
docker run --rm -e DATASET_ID=jeu-qui-n-existe-pas enedis-ingest:etape6; echo $?   # HTTP 404
docker run --rm enedis-ingest:etape6; echo $?                                       # DATASET_ID absent
```

**À retenir :**

- **Digest plutôt que tag** : `3.13-slim` est mobile, le digest est immuable (ici Python 3.13.18). Revers : plus de correctifs automatiques, il faut mettre le digest à jour (Dependabot, Renovate).
- **Labels OCI en fin de Dockerfile** : le commit change à chaque build, et placé plus haut il casserait le cache.
- **Faux positif instructif** : `grep -iE "key|token|secret"` sur `docker history` signale `GPG_KEY`, l'empreinte publique servant à vérifier Python. Ce n'est pas un secret.
- **pyarrow 23.0.1** corrige une faille (6 → 5 hautes côté Python) au prix de 14 Mo.
- **Pas de `HEALTHCHECK`** : il sert aux services qui tournent en continu. Pour un job batch, l'état de santé est le code de sortie. Kubernetes ignore d'ailleurs `HEALTHCHECK` au profit de ses sondes.
- **Échouer tôt** : sans `DATASET_ID`, le job s'arrête avant tout appel réseau.

## Pièges rencontrés

| Symptôme | Cause | Solution |
| --- | --- | --- |
| `pytest` : `no tests ran` | Fichier nommé `tests_ingest.py` | Pytest ne cherche que `test_*.py` |
| `data-docker/` toujours visible dans `git status` | `.gitignore` sans retour à la ligne final : `echo >>` a collé l'entrée à la ligne précédente | Une entrée par ligne, ligne vide finale (`files.insertFinalNewline` dans VS Code) |
| `.gitignore` sans effet sur l'image | Docker ne lit que `.dockerignore` | Maintenir les deux fichiers |
| `pip install` rejoué sans changement de dépendances | Un fichier copié avant (même un dossier de données) a changé | Copier `requirements.txt` seul, avant le code |
| `docker scout` demande une connexion | Compte Docker requis | Trivy en conteneur (commande plus haut) |
| `brew install trivy` compile depuis les sources | macOS 14 plus pris en charge par Homebrew | Lancer les outils en conteneur |
| Taille d'image incohérente | Build lancé sous un mauvais tag (`etape4` au lieu de `etape5`) | Vérifier le tag ; `git checkout etape-N` pour reconstruire une étape |
| Rebuild de 1 s « trop beau » | Aucun fichier modifié : tout venait du cache | Toujours modifier une ligne de code avant de mesurer |
| pytest présent dans l'image finale | pytest installé dans le venv copié en production | Étape `test` séparée de `deps` |
| Script local : écriture refusée dans `/data` | Chemin du conteneur utilisé hors de Docker | `OUTPUT_DIR=./data/bronze` en local |

## Questions d'entretien

1. **`CMD` et `ENTRYPOINT`** : quelle différence, et quand les combiner ?
2. **Pourquoi l'ordre des instructions change-t-il le temps de build ?** (étape 2)
3. **Comment passer un secret à un conteneur sans qu'il reste dans l'image ?** (variables au lancement, `--env-file`, gestionnaire de secrets ; jamais dans le Dockerfile)
4. **Pourquoi ne pas tourner en root ?** (étape 4)
5. **Image ou conteneur : qu'est-ce qui persiste quand le conteneur s'arrête ?** (rien, sauf les volumes montés)
6. **Comment un orchestrateur sait-il qu'un job conteneurisé a échoué ?** (code de sortie, étape 6)
7. **Pagination par décalage ou par curseur ?** (le curseur évite doublons et lignes sautées)
8. **Pourquoi partitionner par version publiée plutôt que par date d'ingestion ?** (idempotence)