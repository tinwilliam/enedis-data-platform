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