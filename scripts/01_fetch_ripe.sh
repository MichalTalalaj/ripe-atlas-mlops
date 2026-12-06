#!/usr/bin/env bash
set -euo pipefail

# Create the output folder if it does not exits
DATA_DIR="/app/data/raw"
mkdir -p "$DATA_DIR"

# Set file names and calculate the timestamp for 15 minutes ago
TIMESTAMP=$(date -u +"%Y%m%d_%H%M%S")
START_EPOCH=$(date -u -d '15 minutes ago' +%s)
RAW_JSON="$DATA_DIR/ripe_${TIMESTAMP}.json"
CLEAN_CSV="$DATA_DIR/ripe_${TIMESTAMP}.csv"

# Download up to 500 ping results from the last hour (RIPE measurement 1001)
curl -sS "https://atlas.ripe.net/api/v2/measurements/1001/results/?start=${START_EPOCH}&limit=500&format=json" -o "$RAW_JSON"

# Convert JSON to CSV, remove quotes and filter rows with missing or zero latency
jq -r '.[] | [.msm_id, .prb_id, .timestamp, .dst_addr, .sent, .rcvd, .min, .avg, .max] | @csv' "$RAW_JSON" \
  | tr -d '"' \
  | awk -F',' '$7 != "" && $8 != "" && $9 != "" && $7 > 0 {print $0}' > "$CLEAN_CSV"

# Print how many rows were saved
echo "[$(date -u)] Pobrano i przefiltrowano $(wc -l < "$CLEAN_CSV") rekordów do $CLEAN_CSV"
