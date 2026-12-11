# RIPE Atlas Network Degradation Detection (End-to-End MLOps Pipeline)

An automated, containerized Data Engineering & MLOps pipeline that ingests live global internet measurement data from the **RIPE Atlas API**, processes it through a three-layer **PostgreSQL** data warehouse (`raw` -> `staging` -> `analytics`), versions datasets with **DVC**, and trains a baseline **CatBoost** classifier tracked via **MLflow** to predict network degradation events.

---

## Architecture Overview

1. **Ingestion (`scripts/01_fetch_ripe.sh`):** Hourly cron job (`XX:05`, guarded by `flock`) fetches a 15-minute window of RIPE Atlas ping data (`msm_id=1001`) and stream-filters it via `curl`, `jq`, and `awk`.
2. **Data Warehouse (`scripts/02_load_to_pg.sh` & `03_run_transforms.sh`):**
   - `raw.ping_measurements` (`sql/V1__init_raw.sql`): Deduplicated bulk ingestion via `\copy`.
   - `staging.ping_cleaned` (`sql/V2__staging_clean.sql`): Computes packet loss %, jitter (`rtt_max - rtt_min`), and removes outliers.
   - `analytics.ml_network_degradation` (`sql/V3__analytics_ml.sql`): Computes per-probe rolling median RTT & 90th percentile jitter and defines the binary target (`is_degraded`).
3. **Dataset Versioning (`scripts/04_export_dataset.sh`):** Exports the latest 100,000 feature rows to `data/processed/ml_dataset.parquet` tracked by **DVC**.
4. **Baseline Model (`src/train_baseline.py`):** Chronological 80/20 split training a `CatBoostClassifier`, logging parameters, metrics, and model artifacts to **MLflow**.

---

## Repository Structure

- `cron/crontab` — Hourly schedule (`/etc/cron.d/ripe-pipeline`) guarded by `flock`
- `data/processed/ml_dataset.parquet.dvc` — DVC pointer for the versioned ML dataset
- `scripts/01_fetch_ripe.sh` .. `04_export_dataset.sh` — UNIX CLI ETL pipeline scripts
- `sql/V1__init_raw.sql` .. `V3__analytics_ml.sql` — PostgreSQL schema evolution & feature views
- `src/train_baseline.py` — Chronological train/test split, CatBoost training & MLflow logging
- `Dockerfile` & `docker-compose.yml` — Orchestrates PostgreSQL (`:5433`), MLflow (`:5000`), and ETL worker

---

## Quick Start

### 1. Start the Infrastructure
    git clone https://github.com/MichalTalalaj/ripe-atlas-mlops.git
    cd ripe-atlas-mlops
    docker-compose up -d --build

Running services:
- **PostgreSQL Data Warehouse (`ripe_dw`):** `localhost:5433` (DB: `ripe_warehouse`, User: `mlops`)
- **MLflow Tracking Server (`ripe_mlflow`):** `http://localhost:5000`
- **ETL & ML Worker (`ripe_etl`):** Runs automated ingestion every hour at `XX:05` via `/etc/cron.d/ripe-pipeline`

### 2. Run the ETL Pipeline Manually (Initial Data Load)
    docker exec ripe_etl bash -c "/app/scripts/01_fetch_ripe.sh && /app/scripts/02_load_to_pg.sh && /app/scripts/03_run_transforms.sh && /app/scripts/04_export_dataset.sh"

### 3. Train the Baseline Model
    docker exec ripe_etl python3 /app/src/train_baseline.py

Inspect metrics, parameters, and the serialized CatBoost artifact in the **MLflow UI** at `http://localhost:5000`.

### 4. Check Automated Cron Logs
    docker exec ripe_etl cat /var/log/cron_pipeline.log

---

## Baseline Model Results (`CatBoostClassifier`)

Trained on a chronological **80/20 split** (`50,000` most recent records, `100` iterations, `auto_class_weights="Balanced"`):

| Metric | Score | Notes |
| :--- | :---: | :--- |
| **ROC-AUC** | `0.9520` | Strong separation between normal traffic and network degradation |
| **Recall** | `0.9074` | Captures >90% of actual degradation events (early-warning priority) |
| **Precision** | `0.1713` | Expectedly low due to class imbalance (~1.8% positives) and default `0.5` threshold |
| **F1-Score** | `0.2882` | Baseline benchmark for downstream threshold tuning & feature engineering |

---

## Next Steps for the Team

1. **Model Optimization & Feature Engineering (`src/`):** Perform decision threshold tuning to improve `Precision` and `F1-Score` while preserving high `Recall`; add temporal/delta features and benchmark LightGBM / XGBoost in MLflow.
2. **Model Serving & Monitoring:** Load the best registered model from MLflow and expose a prediction API (FastAPI) or live monitoring dashboard (Streamlit).

---

## Getting the Data (DVC + Google Drive)

Datasets are versioned with DVC; the shared remote is a Google Drive folder (`gdrive`). Ask Michał for the OAuth client ID/secret (never commit them).

    pip install "dvc[gdrive]"          # or use the system dvc if `dvc version` lists gdrive
    git clone https://github.com/MichalTalalaj/ripe-atlas-mlops.git
    cd ripe-atlas-mlops
    dvc remote modify --local gdrive gdrive_client_id '<CLIENT_ID>'
    dvc remote modify --local gdrive gdrive_client_secret '<CLIENT_SECRET>'
    dvc pull

The first `dvc pull` prints a Google login URL. Log in with the Google account that has access to the shared folder.
On a headless VM: open the URL in your host browser; after login it redirects to `http://localhost:8090/?...` and shows a connection error — copy that full address and run `curl -s "<address>"` in a second terminal on the VM.
Credentials are cached in `~/.cache/pydrive2fs/`; in testing mode Google expires them after 7 days — delete that folder and log in again.

After updating the dataset: `dvc add data/processed/ml_dataset.parquet && git add data/processed/ml_dataset.parquet.dvc && git commit -m "data: ..." && dvc push`

---

## For the ML Engineer: training and experiments

The model predicts whether a probe's **next 15-minute block** will be degraded (`next_block_degraded`),
using only the current block and the past (see `sql/V4__block_features_next_block_label.sql`).
Every model must beat the **persistence baseline** ("next block = current block", `persistence_f1` in `reports/metrics.json`).

You do not need the data warehouse. Get the versioned dataset and run training in a one-off container (no cron, no DB):

    dvc pull                                    # on the host (see "Getting the Data")
    docker-compose build etl_worker
    docker-compose up -d mlflow                 # UI: http://localhost:5000
    alias ripe-dvc='docker-compose run --rm --no-deps -u "$(id -u):$(id -g)" -e HOME=/tmp -e USER="$(id -un)" etl_worker dvc'
    ripe-dvc repro                              # reproduces the committed model; "Stage 'train' didn't change" is fine

(On the machine where the full stack runs, use `docker exec -u "$(id -u):$(id -g)" -e HOME=/tmp -e USER="$(id -un)" -w /app ripe_etl dvc ...` instead.)

Experiments: every setting is in `params.yaml`.

    ripe-dvc exp run -S model.catboost.depth=8 -S threshold.strategy=fixed -S threshold.fixed=0.5
    ripe-dvc exp run -S model.name=logreg
    ripe-dvc exp show --only-changed           # compare; every run is also logged to MLflow
    ripe-dvc exp apply <exp-name>              # keep the best one, then commit dvc.lock, params.yaml, reports/ and `dvc push`

Adding a model (e.g. LightGBM): add the package to `requirements.txt`, write a builder in `src/models.py`,
register it in `BUILDERS`, add its parameters under `model:` in `params.yaml`, then `ripe-dvc exp run -S model.name=lightgbm`.

Open questions for the ML work:
1. Threshold: chosen on a small validation period, it is very conservative. Compare strategies (fixed, max F1, target recall).
2. Features: probe id as a categorical feature (CatBoost `cat_features`), longer lags (3 h, 6 h), RTT trend in the last hour.
3. Models: LightGBM / XGBoost vs CatBoost vs logistic regression, all with the same `src/evaluate.py`.
4. Retrain on newer dataset snapshots and report how metrics change as the history grows.
