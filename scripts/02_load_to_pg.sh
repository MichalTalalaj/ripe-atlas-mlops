#!/usr/bin/env bash
set -euo pipefail

# Find the newest CSV file in /app/data/raw/
LATEST_CSV=$(ls -t /app/data/raw/ripe_*.csv 2>/dev/null | head -n 1)

# Exit if no CSV file was found or if it was empty
if [ -z "$LATEST_CSV" ] || [ ! -s "$LATEST_CSV" ]; then
    echo "Brak nowego pliku CSV do załadowania."
    exit 0
fi

# Load the newest CSV file into a temporary table
# then append new rows to raw.ping_measurements (with time converted to UTC and skipping duplicates)
psql -v ON_ERROR_STOP=1 <<EOSQL
CREATE TEMP TABLE tmp_ripe (
    msm_id INT,
    prb_id INT,
    ts_epoch BIGINT,
    dst_addr TEXT,
    sent INT,
    rcvd INT,
    rtt_min DOUBLE PRECISION,
    rtt_avg DOUBLE PRECISION,
    rtt_max DOUBLE PRECISION
);

\copy tmp_ripe FROM '$LATEST_CSV' WITH (FORMAT csv);

INSERT INTO raw.ping_measurements (msm_id, prb_id, measured_at, dst_addr, sent, rcvd, rtt_min, rtt_avg, rtt_max)
SELECT 
    msm_id,
    prb_id,
    to_timestamp(ts_epoch) AT TIME ZONE 'UTC',
    dst_addr,
    sent,
    rcvd,
    rtt_min,
    rtt_avg,
    rtt_max
FROM tmp_ripe
ON CONFLICT (msm_id, prb_id, measured_at) DO NOTHING;
EOSQL

# Print confirmation message
echo "[$(date -u)] Załadowano dane z $LATEST_CSV do raw.ping_measurements"
