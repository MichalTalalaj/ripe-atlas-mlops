#!/usr/bin/env bash
set -euo pipefail

DATA_DIR="/app/data/raw"
mkdir -p "$DATA_DIR"

TIMESTAMP=$(date -u +"%Y%m%d_%H%M%S")
START_EPOCH=$(date -u -d '1 hour ago' +%s)
RAW_JSON="$DATA_DIR/ripe_${TIMESTAMP}.json"
CLEAN_CSV="$DATA_DIR/ripe_${TIMESTAMP}.csv"

# Pobranie wyników z ostatniej godziny dla publicznego pomiaru RIPE Atlas (ID 1001 - K-root DNS ping)
curl -sS "https://atlas.ripe.net/api/v2/measurements/1001/results/?start=${START_EPOCH}&limit=500&format=json" -o "$RAW_JSON"

# Parsowanie JSON przez jq i filtrowanie niepoprawnych pomiarów przez awk
jq -r '.[] | [.msm_id, .prb_id, .timestamp, .dst_addr, .sent, .rcvd, .min, .avg, .max] | @csv' "$RAW_JSON" \
  | tr -d '"' \
  | awk -F',' '$7 != "" && $8 != "" && $9 != "" && $7 > 0 {print $0}' > "$CLEAN_CSV"

echo "[$(date -u)] Pobrano i przefiltrowano $(wc -l < "$CLEAN_CSV") rekordów do $CLEAN_CSV"
