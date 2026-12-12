# ADR 0001 — Image Docker du job d'ingestion Enedis

- **Statut :** accepté
- **Date :** 2026-12-12
- **Périmètre :** `ingestion/Dockerfile`, `ingestion/.dockerignore`, `ingestion/requirements.txt`

## Contexte

Le job `ingest.py` télécharge le jeu de données open data Enedis `consommation-electrique-par-secteur-dactivite-region` (9 168 lignes, API Data Fair, jeu virtuel lu par pagination `/lines`) et l'écrit en Parquet dans la couche bronze, partitionné par version publiée (`finalizedAt`). Le job est idempotent : relancé sur une version déjà ingérée, il s'arrête sans rien télécharger.

C'est un **job batch** : il démarre, s'exécute en environ une minute, puis s'arrête. Il sera lancé par un orchestrateur (Airflow, puis Kubernetes) et son image sera reconstruite en CI à chaque commit.

Contraintes retenues pour l'image :

1. **Sécurité** : surface d'attaque minimale, pas d'exécution en root, aucun secret embarqué.
2. **Temps de build** : un changement de code doit se reconstruire en quelques secondes, indépendamment du réseau.
3. **Taille** : image légère à stocker, pousser et télécharger.
4. **Fiabilité** : aucune image produite si les tests échouent ; un échec du job doit être détectable par l'orchestrateur.
5. **Reproductibilité et traçabilité** : un même Dockerfile doit produire la même image dans six mois, et l'on doit pouvoir relier une image au commit qui l'a produite.

## Options envisagées

| Sujet | Options | Retenue |
| --- | --- | --- |
| Image de base | `python:3.13` complète · `python:3.13-alpine` · `python:3.13-slim` | `slim` |
| Contenu copié | `COPY .` sans filtre · `.dockerignore` + copie ciblée de `src/` | copie ciblée |
| Ordre des couches | code puis dépendances · dépendances puis code | dépendances d'abord |
| Utilisateur | root (défaut) · utilisateur dédié UID 1000 | `app` (UID 1000) |
| Structure du build | une étape · multi-stage `deps` / `test` / `runtime` | multi-stage |
| Version de la base | tag mobile `3.13-slim` · tag précis · digest `@sha256` | digest |
| Supervision | `HEALTHCHECK` · code de sortie du processus | code de sortie |

## Décision

Image multi-stage sur `python:3.13-slim` épinglée par digest (Python 3.13.18), en trois étapes :

- **`deps`** installe les dépendances de production dans un venv `/opt/venv`, avant toute copie du code ;
- **`test`** part de `deps`, ajoute pytest, copie le code et les tests, puis lance `pytest`. Il crée le fichier témoin `/tests-passed` seulement si les tests passent ;
- **`runtime`** repart d'une base propre, crée l'utilisateur `app` (UID 1000) propriétaire du seul dossier `/data`, récupère le témoin de `test` (ce qui force l'exécution des tests), le venv de `deps` et `src/`. Le code reste propriété de root, en lecture seule pour `app`.

S'y ajoutent `PYTHONUNBUFFERED`, `PYTHONDONTWRITEBYTECODE` et `PIP_DISABLE_PIP_VERSION_CHECK`, `pip install --no-cache-dir`, des labels OCI (`version`, `revision` = commit Git) placés en fin de Dockerfile, et la montée de `pyarrow` de 18.1.0 à 23.0.1.

### Mesures à l'appui

Rebuild mesuré après modification d'une ligne de `src/ingest.py`. Vulnérabilités : scan Trivy, sévérités CRITICAL et HIGH.

| Étape | Taille | Rebuild | Couches | Critiques / hautes |
| --- | --- | --- | --- | --- |
| 0 — Naïf (`python:3.13`, `COPY .`) | 1 740 Mo | 346 s | 10 | 5 / 494 |
| 1 — `slim` + `.dockerignore` | 505 Mo | 98 s | 7 | 0 / 62 |
| 2 — Dépendances avant le code | 433 Mo | 5 s | 8 | 0 / 62 |
| 3 — Variables Python | 424 Mo | 2 s | 8 | 0 / 62 |
| 4 — Utilisateur non-root | 424 Mo | 3 s | 9 | 0 / 62 |
| 5 — Multi-stage + tests | 435 Mo | 2 s | 9 | 0 / 62 |
| 6 — Digest, labels, pyarrow 23 | 449 Mo | 3 s | 9 | 0 / 61 |

### Justification des choix

- **`slim` plutôt que l'image complète.** C'est le gain le plus fort du travail : taille divisée par 3,4, failles critiques et hautes divisées par 8, et suppression des 5 failles critiques. Aucune faille n'a été corrigée : on a **retiré les logiciels qui les portaient** (en-têtes du noyau, client SSH, client MariaDB, wget, Perl), inutiles pour le job.
- **`slim` plutôt qu'`alpine` (non mesuré).** Alpine utilise la bibliothèque C musl. Les paquets compilés comme pyarrow risquent de ne pas y être disponibles en version précompilée, ce qui imposerait de les compiler : build plus long et plus fragile, pour un gain de taille incertain. À vérifier si la taille devient critique.
- **`.dockerignore`.** Sans lui, `COPY .` embarquait `.venv/` (une copie des dépendances compilée pour macOS), `.git/` (tout l'historique) et les données. Le `.gitignore` est sans effet sur Docker.
- **Dépendances avant le code.** Le rebuild passe de 98 s à 5 s puis 2-3 s, et ne dépend plus du réseau (CPU à 35 % au lieu de 0-1 % en attente de téléchargements). Une couche de plus, mais c'est cette séparation qui rend le cache efficace.
- **`PYTHONUNBUFFERED`.** Vérifié : sans cette variable, les sorties n'apparaissent qu'à la fin du processus. Avec, elles arrivent en temps réel, ce qui est indispensable pour suivre ou diagnostiquer le job depuis l'orchestrateur. `PYTHONDONTWRITEBYTECODE` a en outre évité 482 fichiers `.pyc` (-9 Mo).
- **Utilisateur non-root.** Vérifié : `whoami` renvoie `app`, et une tentative d'écriture dans `/app/src` échoue (`Permission denied`). Placer la création de l'utilisateur après `pip install` préserve le cache des dépendances.
- **Multi-stage avec tests forcés.** Vérifié : un test cassé fait échouer le build et aucune image n'est créée. pytest est absent de l'image finale (`ModuleNotFoundError`). La ligne `COPY --from=test /tests-passed` est nécessaire : sans dépendance de `runtime` vers `test`, BuildKit ignorerait l'étape de test.
- **Digest plutôt que tag.** Le tag `3.13-slim` est mobile ; le digest désigne une image immuable. Le build est reproductible, et la version réelle de Python est connue (3.13.18).
- **Code de sortie plutôt que `HEALTHCHECK`.** Un `HEALTHCHECK` sert à surveiller un service qui tourne en continu. Pour un job batch, l'état de santé est le code de sortie. Vérifié : jeu de données inexistant (HTTP 404) → code 1 ; `DATASET_ID` absent → code 1, dès le démarrage. Kubernetes ignore de toute façon `HEALTHCHECK` au profit de ses propres sondes.
- **pyarrow 23.0.1.** Corrige CVE-2026-25087 (6 → 5 failles hautes côté Python). Montée de version majeure validée par les tests et une ingestion complète en local.

## Conséquences

### Positives

- Image 4 fois plus légère et rebuild 115 fois plus rapide que la version naïve.
- Aucune faille critique ; 61 failles hautes au lieu de 494.
- Aucune image ne peut être produite si les tests échouent.
- Le job ne peut pas modifier son propre code ; il n'écrit que dans `/data`.
- Toute image est traçable jusqu'à son commit (`docker inspect` → `org.opencontainers.image.revision`).

### Coûts acceptés

- **+11 Mo** avec le multi-stage : le venv contient sa propre copie de pip, en plus de celle de l'image de base. Acceptable en échange de la garantie apportée par les tests.
- **+14 Mo** avec pyarrow 23.0.1 : prix de la correction d'une faille de sécurité.
- **Plus de mises à jour automatiques de la base.** Le digest fige aussi les failles système : les correctifs Debian ne seront intégrés qu'en mettant le digest à jour.
- **Un premier build plus long** à chaque changement de dépendances, de la variable `ENV` ou du digest, puisque la couche `pip install` est alors reconstruite.

### Risques et points de vigilance

- **56 failles hautes restent dans la base Debian**, pour la plupart sans correctif disponible (statut « affected »). Elles ne dépendent pas de nous, mais doivent être suivies.
- **Droits sur les volumes montés.** Sur macOS, Docker Desktop traduit les droits et l'écriture dans le dossier monté fonctionne. Sur un hôte Linux (runner de CI, EC2), le dossier monté doit être accessible en écriture à l'UID 1000, sinon le job échouera avec une `PermissionError`.
- **Fausses alertes du contrôle des secrets.** Un `grep` sur `docker history` signale la clé publique GPG de Python (`GPG_KEY`), qui n'est pas un secret. Il faut un scanner dédié (Trivy `--scanners secret`, gitleaks).

### Actions de suivi

1. Automatiser la mise à jour du digest et des dépendances (Dependabot ou Renovate).
2. Ajouter le scan Trivy à la CI (kata 3), avec échec du pipeline en cas de faille critique.
3. Créer le venv sans pip (`python -m venv --without-pip` puis `pip --python /opt/venv/bin/python install`) pour récupérer environ 11 Mo et retirer les failles portées par cette copie de pip.
4. Remplacer les traces Python brutes par des messages d'erreur journalisés, en conservant le code de sortie 1.
5. Lire la configuration dans `main()` plutôt qu'à l'import, pour simplifier les tests.
6. Sur S3, repenser l'écriture atomique (pas de renommage natif) : fichier de données puis marqueur `_SUCCESS`.