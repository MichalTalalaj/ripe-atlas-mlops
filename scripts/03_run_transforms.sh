#!/usr/bin/env bash
set -euo pipefail
export PGOPTIONS='-c client_min_messages=warning'

# Schema changes live in sql/V*.sql and are applied once by 00_migrate.sh.
# Here we only move new data: raw -> staging (procedure) and rebuild the 15-min block aggregates.
psql -v ON_ERROR_STOP=1 -q -c "CALL staging.refresh_staging();"
psql -v ON_ERROR_STOP=1 -q -c "REFRESH MATERIALIZED VIEW analytics.probe_blocks;"

echo "[$(date -u)] Odświeżono staging.ping_cleaned i analytics.probe_blocks."
