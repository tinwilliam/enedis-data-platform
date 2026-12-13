# Image dbt construite par le projet : les images officielles de dbt Labs sur GHCR
# s'arrêtent à la version 1.9, trop ancienne pour la syntaxe de tests utilisée ici.
ARG PYTHON_IMAGE=python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7

FROM ${PYTHON_IMAGE}
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    DBT_PROFILES_DIR=/usr/app \
    DBT_SEND_ANONYMOUS_USAGE_STATS=false \
    PATH="/opt/venv/bin:$PATH"

# 1. dbt lui-même (couche mise en cache tant que requirements.txt ne change pas)
RUN python -m venv /opt/venv
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt

# 2. le projet, propriété de l'utilisateur non-root (dbt écrit target/ et logs/ à côté)
# WORKDIR crée le dossier au nom de root, et COPY --chown ne change que les fichiers copiés :
# sans ce chown, dbt ne peut pas y créer dbt_packages/, logs/ ni target/.
RUN useradd --create-home --uid 1000 app \
 && mkdir /usr/app && chown app:app /usr/app
WORKDIR /usr/app
COPY --chown=app:app . .
USER app

# 3. les paquets dbt sont installés au build : l'exécution n'a pas besoin d'Internet
RUN dbt deps

ARG VERSION=dev
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="enedis-transform" \
      org.opencontainers.image.description="Projet dbt : couche silver et tests de qualité sur les données Enedis" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}"

ENTRYPOINT ["dbt"]
CMD ["build"]
