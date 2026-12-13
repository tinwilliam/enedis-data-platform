# Plateforme de données Enedis : les commandes du quotidien.
# Première fois : cp .env.example .env (puis choisir les mots de passe), et make.

SHELL    := /bin/bash
COMPOSE  := docker compose
SERVICES := postgres postgres-exporter prometheus grafana

# Le commit courant est gravé dans les labels des images construites
export GIT_SHA := $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)

.DEFAULT_GOAL := all
.PHONY: help all env build up pipeline status docs logs down clean

help: ## Affiche cette aide
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  make %-9s %s\n", $$1, $$2}'

all: build up pipeline status ## Tout : images, services, puis ingest → load → dbt

env: ## Vérifie que le fichier .env existe
	@test -f .env || { echo "Fichier .env absent : lance 'cp .env.example .env' et choisis tes mots de passe."; exit 1; }

build: env ## Construit les images (les tests unitaires tournent pendant le build)
	$(COMPOSE) build

up: env ## Démarre la base et la supervision, et attend qu'elles soient prêtes
	$(COMPOSE) up -d --wait $(SERVICES)

pipeline: env ## Lance la chaîne de jobs : ingest → load → dbt (s'arrête au premier échec)
	$(COMPOSE) run --rm dbt

status: ## État des conteneurs et adresses des outils
	@$(COMPOSE) ps -a
	@echo
	@echo "Grafana    : http://$$($(COMPOSE) port grafana 3000 | sed 's/0.0.0.0/localhost/')"
	@echo "Prometheus : http://$$($(COMPOSE) port prometheus 9090 | sed 's/0.0.0.0/localhost/')"
	@echo "Postgres   : $$($(COMPOSE) port postgres 5432 | sed 's/0.0.0.0/localhost/')"

docs: env ## Documentation dbt et graphe de lignage sur http://localhost:8080 (Ctrl+C pour arrêter)
	$(COMPOSE) run --rm -p 8080:8080 --entrypoint sh dbt \
	  -c "dbt docs generate && dbt docs serve --host 0.0.0.0 --port 8080 --no-browser"

logs: ## Suit les logs de tous les services
	$(COMPOSE) logs -f

down: ## Arrête et supprime les conteneurs, CONSERVE les données
	$(COMPOSE) down

clean: ## Supprime conteneurs ET volumes (toutes les données), après confirmation
	@read -p "Supprimer TOUTES les données (volumes) ? [o/N] " r && [ "$$r" = "o" ] && $(COMPOSE) down -v || echo "Annulé."
