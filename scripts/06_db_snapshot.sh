#!/usr/bin/env bash
set -euo pipefail

# Dump the whole warehouse (all schemas, data and migration history) to one compressed file.
# The file is versioned with DVC, so teammates can work on the dashboard with real data
# without running the ingestion pipeline themselves (restore: 07_db_restore.sh).
OUT_DIR="${OUT_DIR:-/app/data/snapshots}"
OUT="$OUT_DIR/warehouse.dump"
mkdir -p "$OUT_DIR"

pg_dump -Fc --no-owner -f "$OUT.tmp"
mv "$OUT.tmp" "$OUT"

echo "[$(date -u)] Warehouse snapshot -> $OUT ($(du -h "$OUT" | cut -f1)), schema version $(psql -At -c 'SELECT max(version) FROM public.schema_migrations')"
