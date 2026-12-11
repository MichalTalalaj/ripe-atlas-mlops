#!/usr/bin/env bash
set -euo pipefail

# Export the ML feature view (analytics.ml_block_features) to Parquet.
# Run daily by cron; a snapshot of this file is versioned with DVC (see README: "Dataset snapshots").
OUT_DIR="${OUT_DIR:-/app/data/processed}"
OUT="$OUT_DIR/block_features.parquet"
mkdir -p "$OUT_DIR"
TMP_CSV=$(mktemp "$OUT_DIR/.block_features.XXXXXX.csv")
trap 'rm -f "$TMP_CSV"' EXIT

# Server-side query, streamed to CSV by psql (no pandas<->DB driver involved)
psql -v ON_ERROR_STOP=1 -q -c "\copy (SELECT * FROM analytics.ml_block_features ORDER BY block_start, prb_id) TO '$TMP_CSV' WITH (FORMAT csv, HEADER)"

# CSV -> Parquet, written atomically so readers never see a half-written file
python3 - "$TMP_CSV" "$OUT" <<'PYEOF'
import os, sys
import pandas as pd

src, out = sys.argv[1], sys.argv[2]
df = pd.read_csv(src, parse_dates=["block_start"])
df.to_parquet(out + ".tmp", index=False)
os.replace(out + ".tmp", out)
print(f"{len(df)} rows, {df['prb_id'].nunique()} probes, "
      f"{df['next_block_degraded'].notna().sum()} labelled, "
      f"blocks {df['block_start'].min()} .. {df['block_start'].max()}")
PYEOF

echo "[$(date -u)] Wyeksportowano analytics.ml_block_features -> $OUT"
