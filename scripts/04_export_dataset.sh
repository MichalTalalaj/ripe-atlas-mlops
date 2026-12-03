#!/usr/bin/env bash
set -euo pipefail

mkdir -p /app/data/processed

python3 - << 'PYEOF'
import os
import pandas as pd
import psycopg2

conn = psycopg2.connect(
    host=os.environ.get("PGHOST", "postgres"),
    user=os.environ.get("PGUSER", "mlops"),
    password=os.environ.get("PGPASSWORD", "mlops_secret"),
    dbname=os.environ.get("PGDATABASE", "ripe_warehouse")
)

df = pd.read_sql("SELECT * FROM analytics.ml_network_degradation;", conn)
df.to_parquet("/app/data/processed/ml_dataset.parquet", index=False)
print(f"Wyeksportowano {len(df)} wierszy do /app/data/processed/ml_dataset.parquet")
conn.close()
PYEOF
