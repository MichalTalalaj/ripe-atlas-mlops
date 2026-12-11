#!/usr/bin/env bash
set -euo pipefail

# Restore a warehouse snapshot made by 06_db_snapshot.sh (get it with `dvc pull`).
# Existing objects are dropped first, so this can be re-run to refresh a local copy.
SNAPSHOT="${1:-/app/data/snapshots/warehouse.dump}"
[ -f "$SNAPSHOT" ] || { echo "Snapshot $SNAPSHOT not found - run 'dvc pull' first" >&2; exit 1; }

export PGOPTIONS='-c client_min_messages=warning'
pg_restore --clean --if-exists --no-owner -d "$PGDATABASE" "$SNAPSHOT"

echo "[$(date -u)] Restored $SNAPSHOT: $(psql -At -c 'SELECT count(*) FROM raw.ping_measurements') raw rows, $(psql -At -c 'SELECT count(*) FROM analytics.predictions') predictions, schema version $(psql -At -c 'SELECT max(version) FROM public.schema_migrations')"
