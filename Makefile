# Shortcuts for the whole project. `make help` lists them.
# On the machine that runs the full stack use the plain targets; teammates use the targets marked (teammates).

DC    ?= docker-compose
# Run inside the worker as the host user, so files written into the repo are not owned by root
AS_ME  = -u "$$(id -u):$$(id -g)" -e HOME=/tmp -e USER="$$(id -un)"
HOURS ?= 24

.PHONY: help up down ps status logs etl backfill export train exp-show predict predict-history snapshot psql \
        dashboard restore train-standalone

help: ## List commands
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-17s %s\n", $$1, $$2}'

up: ## Build and start everything: Postgres, MLflow, ETL worker (cron), dashboard
	$(DC) up -d --build

down: ## Stop all containers (database and MLflow data are kept in volumes)
	$(DC) down

ps: ## Running containers and ports
	@docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'

status: ## Health check: containers, schema version, newest block, last prediction, last log lines
	@docker ps --format 'table {{.Names}}\t{{.Status}}'
	@docker exec ripe_dw psql -U mlops -d ripe_warehouse -c "SELECT (SELECT max(version) FROM public.schema_migrations) AS schema_version, (SELECT max(block_start) FROM analytics.probe_blocks) AS newest_block, (SELECT count(*) FROM analytics.probe_blocks WHERE block_start = (SELECT max(block_start) FROM analytics.probe_blocks)) AS probes, (SELECT max(predicted_at) FROM analytics.predictions) AS last_prediction;"
	@tail -n 4 logs/pipeline.log 2>/dev/null || echo "(no logs/pipeline.log yet)"

logs: ## Follow the pipeline log
	tail -f logs/pipeline.log

etl: ## Run one ETL cycle now (migrate, fetch, load, transform, predict)
	docker exec ripe_etl flock /tmp/ripe_pipeline.lock /app/scripts/etl_cycle.sh

backfill: ## Re-fetch missing 15-min blocks of the last HOURS hours (default 24)
	docker exec ripe_etl flock /tmp/ripe_pipeline.lock /app/scripts/05_backfill.sh $(HOURS)

export: ## Export analytics.ml_block_features to data/processed/block_features.parquet
	docker exec $(AS_ME) ripe_etl /app/scripts/04_export_dataset.sh

train: ## dvc repro - retrain if data, code or params.yaml changed
	docker exec $(AS_ME) -w /app ripe_etl dvc repro

exp-show: ## Compare DVC experiments
	docker exec $(AS_ME) -w /app ripe_etl dvc exp show --only-changed

predict: ## Score the newest block with models/model.pkl
	docker exec ripe_etl python3 /app/src/predict.py

predict-history: ## Score every block since SINCE="YYYY-MM-DD HH:MM" (UTC)
	docker exec ripe_etl python3 /app/src/predict.py --since "$(SINCE)"

snapshot: ## New data version: export + warehouse dump + retrain + dvc push (then commit what it prints)
	docker exec $(AS_ME) ripe_etl /app/scripts/04_export_dataset.sh
	docker exec $(AS_ME) ripe_etl /app/scripts/06_db_snapshot.sh
	docker exec $(AS_ME) -w /app ripe_etl dvc repro
	dvc add data/snapshots/warehouse.dump
	dvc push
	@echo "Now: git add dvc.lock reports/ data/processed/*.dvc data/snapshots/*.dvc data/snapshots/.gitignore && git commit -m 'data: snapshot ...'"

psql: ## Interactive SQL shell in the warehouse
	docker exec -it ripe_dw psql -U mlops -d ripe_warehouse

dashboard: ## (teammates) Start only Postgres + dashboard, no ingestion cron -> http://localhost:8501
	$(DC) up -d --build postgres dashboard

restore: ## (teammates) Load data/snapshots/warehouse.dump (dvc pull first) into the local Postgres
	$(DC) up -d postgres
	@until docker exec ripe_dw pg_isready -U mlops -q; do sleep 1; done
	$(DC) run --rm --no-deps etl_worker /app/scripts/07_db_restore.sh

train-standalone: ## (teammates) Train in a one-off container without the warehouse or cron
	$(DC) up -d mlflow
	$(DC) run --rm --no-deps $(AS_ME) etl_worker dvc repro
