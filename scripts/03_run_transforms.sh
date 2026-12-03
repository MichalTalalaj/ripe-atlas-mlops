#!/usr/bin/env bash
set -euo pipefail

psql -v ON_ERROR_STOP=1 -f /app/sql/V2__staging_clean.sql
psql -v ON_ERROR_STOP=1 -f /app/sql/V3__analytics_ml.sql
psql -v ON_ERROR_STOP=1 -c "CALL staging.refresh_staging();"

echo "[$(date -u)] Odświeżono warstwy staging oraz analytics."
