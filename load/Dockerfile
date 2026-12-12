# Même modèle que l'image d'ingestion (kata 1) : base figée par digest, tests obligatoires, utilisateur non-root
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
# load ne fait que lire le bronze (monté en lecture seule) : pas de dossier /data à préparer
RUN useradd --create-home --uid 1000 app
COPY --from=test /tests-passed /tmp/tests-passed
COPY --from=deps /opt/venv /opt/venv
WORKDIR /app
COPY src/ ./src/
USER app

ARG VERSION=dev
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="enedis-load" \
      org.opencontainers.image.description="Chargement du bronze Enedis (Parquet) dans le schéma raw de Postgres" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}"

CMD ["python", "src/load.py"]
