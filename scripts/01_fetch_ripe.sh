#!/usr/bin/env bash
set -euo pipefail

DATA_DIR="/app/data/raw"
PROBES_FILE="/app/config/probes.txt"
BLOCK=900   # 15-minute blocks
mkdir -p "$DATA_DIR"

# Last complete 15-minute block [START, STOP), aligned to :00/:15/:30/:45 UTC
NOW=${FETCH_AT:-$(date -u +%s)}   # FETCH_AT=<epoch> fetches the block ending before that moment (used by 05_backfill.sh)
STOP=$(( NOW / BLOCK * BLOCK ))
START=$(( STOP - BLOCK ))
TAG=$(date -u -d "@$START" +"%Y%m%d_%H%M")
RAW_JSON="$DATA_DIR/ripe_${TAG}.json"
CLEAN_CSV="$DATA_DIR/ripe_${TAG}.csv"

# Fixed probe panel -> comma-separated list (ignores comments/blank lines)
PROBE_IDS=$( (grep -Eo '^[0-9]+' "$PROBES_FILE" || true) | paste -sd, -)
[ -n "$PROBE_IDS" ] || { echo "[$(date -u)] ERROR: probe panel $PROBES_FILE is empty or missing" >&2; exit 1; }

# RIPE results endpoint supports only start/stop/probe_ids (limit is ignored)
curl -sS --fail --retry 3 --max-time 120 \
  "https://atlas.ripe.net/api/v2/measurements/1001/results/?start=${START}&stop=$((STOP - 1))&probe_ids=${PROBE_IDS}" \
  -o "$RAW_JSON"

# JSON -> CSV. Keep rows with 100% packet loss (RTT = -1): they are the outages we want to predict.
# Drop only malformed rows (missing probe id or timestamp).
jq -r '.[] | [.msm_id, .prb_id, .timestamp, .dst_addr, .sent, .rcvd, .min, .avg, .max] | @csv' "$RAW_JSON" \
  | tr -d '"' \
  | awk -F',' '$2 != "" && $3 != ""' > "$CLEAN_CSV"

# Keep the raw response, compressed
gzip -f "$RAW_JSON"

echo "[$(date -u)] Block $(date -u -d "@$START" +%H:%M)-$(date -u -d "@$STOP" +%H:%M) UTC: $(wc -l < "$CLEAN_CSV") rows from $(cut -d, -f2 "$CLEAN_CSV" | sort -u | wc -l) probes -> $CLEAN_CSV"
