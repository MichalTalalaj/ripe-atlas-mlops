"""Score 15-minute blocks with the trained model and store the results in analytics.predictions.

Default: score the newest ingested block of every probe (run by cron every 15 minutes).
--since "YYYY-MM-DD HH:MM": score every block from that UTC time (fills the dashboard with history).

Database connection comes from the standard PGHOST/PGUSER/PGPASSWORD/PGDATABASE variables.
"""
import argparse
import hashlib
from datetime import datetime, timedelta, timezone
from pathlib import Path

import joblib
import pandas as pd
import psycopg2
import yaml
from psycopg2.extras import execute_values

ROOT = Path(__file__).resolve().parents[1]
MODEL_PATH = ROOT / "models" / "model.pkl"


def log(msg: str):
    print(f"[{datetime.now(timezone.utc):%a %b %d %H:%M:%S UTC %Y}] {msg}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--since", help="score every block from this UTC time instead of only the newest one")
    args = parser.parse_args()

    if not MODEL_PATH.exists():
        log(f"Predict: no model at {MODEL_PATH} (run `make train` or `dvc pull`), skipping")
        return

    bundle = joblib.load(MODEL_PATH)
    model, features, threshold = bundle["model"], bundle["features"], bundle["threshold"]
    model_version = hashlib.md5(MODEL_PATH.read_bytes()).hexdigest()   # same hash as models/model.pkl in dvc.lock
    min_past_blocks = yaml.safe_load(open(ROOT / "params.yaml"))["data"]["min_past_blocks"]

    if args.since:
        where, params = "block_start >= %s", [args.since]
    else:
        where, params = "block_start = (SELECT max(block_start) FROM analytics.probe_blocks)", []

    with psycopg2.connect("") as conn, conn.cursor() as cur:
        cur.execute(
            f"SELECT prb_id, block_start, {', '.join(features)} FROM analytics.ml_block_features "
            f"WHERE {where} AND n_past_blocks >= %s",
            params + [min_past_blocks],
        )
        df = pd.DataFrame(cur.fetchall(), columns=[c.name for c in cur.description])
        if df.empty:
            log("Predict: no blocks to score")
            return

        proba = model.predict_proba(df[features].astype(float))[:, 1]
        rows = [
            (int(p), b, b + timedelta(minutes=15), float(pr), int(pr >= threshold), float(threshold), model_version)
            for p, b, pr in zip(df["prb_id"], df["block_start"], proba)
        ]
        execute_values(
            cur,
            "INSERT INTO analytics.predictions "
            "(prb_id, block_start, target_block_start, probability, predicted_degraded, threshold, model_version) "
            "VALUES %s ON CONFLICT DO NOTHING",
            rows,
        )

    flagged = sum(r[4] for r in rows)
    log(f"Predict: {len(rows)} probe-blocks scored "
        f"({df['block_start'].min()} .. {df['block_start'].max()}), {flagged} flagged, model {model_version[:8]}")


if __name__ == "__main__":
    main()
