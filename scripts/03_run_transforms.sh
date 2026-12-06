#!/usr/bin/env bash
set -euo pipefail

# Apply/update the staging and analytics SQL definitions, then run the procedure to transform new raw data into staging
psql -v ON_ERROR_STOP=1 -f /app/sql/V2__staging_clean.sql
psql -v ON_ERROR_STOP=1 -f /app/sql/V3__analytics_ml.sql
psql -v ON_ERROR_STOP=1 -c "CALL staging.refresh_staging();"

echo "[$(date -u)] Odświeżono warstwy staging oraz analytics."
