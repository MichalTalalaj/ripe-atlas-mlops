#!/usr/bin/env bash
set -euo pipefail

# One ETL cycle (run by cron every 15 minutes, or `make etl`):
# apply pending migrations -> fetch the last complete 15-min block -> load -> refresh staging/analytics -> predict next block
S=/app/scripts
"$S/00_migrate.sh"
"$S/01_fetch_ripe.sh"
"$S/02_load_to_pg.sh"
"$S/03_run_transforms.sh"
python3 /app/src/predict.py
