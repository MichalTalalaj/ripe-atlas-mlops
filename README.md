# RIPE Atlas: Predicting Network Degradation 15 Minutes Ahead (End-to-End MLOps)

A containerized data pipeline that collects live internet measurements from the **RIPE Atlas API** every 15 minutes,
stores them in a three-layer **PostgreSQL** warehouse (`raw` → `staging` → `analytics`) with versioned schema migrations,
versions datasets, models and warehouse snapshots with **DVC** (Google Drive remote), trains a classifier tracked in
**MLflow**, scores every new block automatically and shows the results on a **Streamlit** dashboard.

**Task:** for each RIPE Atlas probe, predict whether its **next 15-minute block** of pings will be degraded
(any packet loss, or jitter above the probe's usual level), using only the current block and the past.

---

## Team and Roles

| Role | Member | Responsibility |
| :--- | :--- | :--- |
| Data Engineer | Michał Tałałaj | ingestion, warehouse & migrations, automation, DVC, containers |
| ML Engineer | _(name)_ | features, models, threshold choice, experiments (`src/`, `params.yaml`) |
| Data Scientist | _(name)_ | dashboard (`dashboard/`), analysis of results, final report |

---

## Architecture

```mermaid
flowchart LR
    API["RIPE Atlas API<br/>measurement 1001, 300-probe panel"] -->|"curl + jq + awk, every 15 min"| RAW

    subgraph DW["PostgreSQL warehouse (ripe_dw)"]
        RAW[("raw.ping_measurements")] -->|"staging.refresh_staging()"| STG[("staging.ping_cleaned")]
        STG -->|"REFRESH MATERIALIZED VIEW"| BLK[("analytics.probe_blocks")]
        BLK --> FEAT["analytics.ml_block_features<br/>(view: features + label)"]
        PRED[("analytics.predictions")] --> OUT["analytics.prediction_outcomes<br/>(view)"]
        FEAT --> OUT
    end

    FEAT -->|"psql copy, daily"| PQ["block_features.parquet"]
    PQ -->|"dvc repro"| TRAIN["src/train.py"]
    TRAIN --> MODEL["models/model.pkl"]
    TRAIN -->|"params, metrics, model"| MLF["MLflow :5000"]
    MODEL -->|"src/predict.py, every 15 min"| PRED
    OUT --> DASH["Streamlit dashboard :8501"]

    PQ -.->|"dvc push / pull"| GD[("Google Drive<br/>DVC remote")]
    MODEL -.-> GD
    DUMP["warehouse.dump"] -.-> GD
```

**Containers** (`docker-compose.yml`, one Compose network; services reach each other by name, e.g. `postgres:5432`, `mlflow:5000`):

| Service | Container | Port on host | Role |
| :--- | :--- | :--- | :--- |
| `postgres` | `ripe_dw` | 5433 | data warehouse (volume `pg_data`) |
| `mlflow` | `ripe_mlflow` | 5000 | experiment tracking; artifacts are uploaded through the server (volume `mlflow_data`) |
| `etl_worker` | `ripe_etl` | – | cron + all pipeline scripts, training (`dvc repro`) and scoring; the repo is mounted at `/app` |
| `dashboard` | `ripe_dashboard` | 8501 | Streamlit app reading the warehouse |

**Cloud resources:** only Google Drive, as the shared DVC remote (free, already available to every team member,
supported natively by DVC). Everything else runs locally in containers; Kubernetes is not used.

---

## Pipeline and Automation

All jobs run in `ripe_etl` from `cron/crontab`, share one `flock` lock (never overlap) and log to `logs/pipeline.log`.

| When | Job | What it does |
| :--- | :--- | :--- |
| every 15 min (:05, :20, :35, :50) | `scripts/etl_cycle.sh` | `00_migrate` → `01_fetch_ripe` (last complete block) → `02_load_to_pg` → `03_run_transforms` → `src/predict.py` |
| hourly (:12) | `scripts/05_backfill.sh 24` | finds 15-min blocks missing in the last 24 h (e.g. VM paused) and fetches them |
| daily (00:40 UTC) | `scripts/04_export_dataset.sh` | exports `analytics.ml_block_features` to `data/processed/block_features.parquet` |

**Ingestion.** The RIPE results endpoint only supports `start`, `stop` and `probe_ids` (no `limit`), so the pipeline
fetches a fixed **panel of 300 probes** (`config/probes.txt`, chosen with `cut | sort | uniq -c | awk | shuf` from probes
present in every early snapshot). This keeps each request small (~1,100 rows, ~80 KB) and gives every probe a continuous
time series. Pings with 100 % packet loss (RTT = -1) are kept: they are the outages we want to predict.

**UNIX command-line tools used:** `curl` (API, retries), `jq` (JSON → CSV), `awk` / `cut` / `sort` / `uniq` / `shuf` /
`paste` / `grep` / `sed` / `tr` (filtering, probe panel, URL building), `psql \copy` (bulk load and export),
`pg_dump` / `pg_restore` (snapshots), `gzip`, `flock` (job locking), `date` (block arithmetic), `make`.

---

## Data Warehouse and Schema Evolution

Schema changes are numbered SQL files in `sql/`, applied once each by `scripts/00_migrate.sh` (a minimal Flyway-style
runner in bash) and recorded in `public.schema_migrations`. Each file starts with a comment explaining **why** it exists.

| Version | Change | Why |
| :--- | :--- | :--- |
| V1 | `raw.ping_measurements` | land API results as received, deduplicated on `(msm_id, prb_id, measured_at)` |
| V2 | `staging.ping_cleaned` + `refresh_staging()` | packet loss %, jitter, outlier removal |
| V3 | `analytics.ml_network_degradation` (view) | first ML table: label per single ping. **Kept only as the baseline** — it leaks the target (jitter is computed from the same ping's RTTs) and uses whole-history baselines |
| V4 | staging keeps 100 %-loss pings; `analytics.probe_blocks` (materialized view); `analytics.ml_block_features` (view) | fixes V3: 15-min blocks per probe, baselines from the **previous 24 h only**, lag features from the previous hour, label = state of the **next** block |
| V5 | `analytics.predictions`, `analytics.prediction_outcomes` (view) | store model scores with `model_version` (= md5 of `models/model.pkl` in `dvc.lock`) and compare them with the actual outcome and the persistence baseline |

---

## Machine Learning

* **Label** `next_block_degraded`: the next block has any packet loss, or max jitter above
  `max(15 ms, mean + 2·std)` of the probe's past-24 h block jitter (Postgres cannot use `percentile_cont` as a sliding window).
* **Split:** chronological on `block_start` (train → valid → test); the decision threshold is chosen on *valid*, metrics on *test*.
* **Baseline:** persistence ("next block = current block"). A model is only useful if it beats it.
* **Pipeline:** `dvc.yaml` stage `train` (`src/data.py`, `src/models.py`, `src/evaluate.py`, `src/train.py`); all settings in
  `params.yaml`; outputs `models/model.pkl` (DVC), `reports/metrics.json`, `reports/pr_curve.csv`, `reports/feature_importance.csv` (git); every run logged to MLflow.

**First model** (CatBoost, dataset snapshot v1 ≈ 1 day of panel data, test = last 4.5 h, 2.5 % positives):

| | ROC-AUC | PR-AUC | Precision | Recall | F1 |
| :--- | :---: | :---: | :---: | :---: | :---: |
| CatBoost @ threshold chosen on valid (0.92) | 0.855 | 0.220 | 0.500 | 0.167 | 0.250 |
| CatBoost @ recall ≈ 0.30 (from PR curve) | | | 0.301 | 0.303 | |
| Persistence baseline | – | – | 0.274 | 0.280 | 0.277 |

The model ranks blocks well and beats persistence at the same recall, but the threshold picked on a short validation
period is too conservative. Current numbers: `reports/metrics.json` (`make exp-show` for all experiments).
The V3 baseline (`src/train_baseline.py`, ROC-AUC 0.95) is not comparable: its label leaks into its features.

---

## Setup

Requirements: Docker + docker-compose, git, make, DVC with Google Drive support (`pip install "dvc[gdrive]"`).

    git clone https://github.com/MichalTalalaj/ripe-atlas-mlops.git
    cd ripe-atlas-mlops
    cp .env.example .env                 # database credentials (defaults work)
    make up                              # Postgres, MLflow, ETL worker with cron, dashboard
    make etl                             # first cycle now (creates the schema), then cron takes over
    make backfill HOURS=24               # optional: fetch the last day of history
    make status

Open MLflow at http://localhost:5000 and the dashboard at http://localhost:8501.
All commands: `make help`. Environment variables: `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` (`.env`);
the worker gets `PG*` and `MLFLOW_TRACKING_URI` from `docker-compose.yml`. Python dependencies are pinned in
`requirements.txt` (worker) and `dashboard/requirements.txt`; the Docker images are the reproducible environment.

### Getting the data (DVC + Google Drive)

Ask Michał for the OAuth client ID/secret (never commit them), then:

    dvc remote modify --local gdrive gdrive_client_id '<CLIENT_ID>'
    dvc remote modify --local gdrive gdrive_client_secret '<CLIENT_SECRET>'
    dvc pull

The first `dvc pull` prints a Google login URL. Log in with the Google account that has access to the shared folder.
On a headless VM: open the URL in your host browser; after login it redirects to `http://localhost:8090/?...` and shows
a connection error — copy that full address and run `curl -s "<address>"` in a second terminal on the VM.
Credentials are cached in `~/.cache/pydrive2fs/`; Google expires them after 7 days (app in testing mode) — delete that folder and log in again.

Versioned with DVC: `data/processed/block_features.parquet` (features), `models/model.pkl` (model, via `dvc.lock`),
`data/snapshots/warehouse.dump` (whole warehouse), `data/processed/ml_dataset.parquet` (V3 baseline data).
A new version of all of them: `make snapshot`, then commit the files it lists.

---

## For the ML Engineer: training and experiments

You do not need the warehouse. After `dvc pull`, train in a one-off container (no cron, no DB):

    make train-standalone                       # MLflow UI: http://localhost:5000
    alias ripe-dvc='docker-compose run --rm --no-deps -u "$(id -u):$(id -g)" -e HOME=/tmp -e USER="$(id -un)" etl_worker dvc'

Do not run `make up` on your machine: its cron would start collecting into your own empty database and overwrite
`block_features.parquet` at night. (On the machine with the full stack use `make train` / `make exp-show`.)

Experiments — every setting is in `params.yaml`:

    ripe-dvc exp run -S model.catboost.depth=8 -S threshold.strategy=fixed -S threshold.fixed=0.5
    ripe-dvc exp run -S model.name=logreg
    ripe-dvc exp show --only-changed           # compare; every run is also in MLflow
    ripe-dvc exp apply <exp-name>              # keep the best, then commit dvc.lock, params.yaml, reports/ and `dvc push`

Adding a model (e.g. LightGBM): add the package to `requirements.txt`, write a builder in `src/models.py`, register it in
`BUILDERS`, add its parameters under `model:` in `params.yaml`, then `ripe-dvc exp run -S model.name=lightgbm`.

Open questions:
1. Threshold: chosen on a short validation period it is very conservative. Compare strategies (fixed, max F1, target recall).
2. Features: probe id as a categorical feature (CatBoost `cat_features`), longer lags (3 h, 6 h), RTT trend in the last hour.
3. Models: LightGBM / XGBoost vs CatBoost vs logistic regression, all through the same `src/evaluate.py`.
4. Retrain on newer snapshots and report how metrics change as the history grows.

## For the Data Scientist: dashboard and report

Work on a full local copy of the warehouse, without running the ingestion:

    dvc pull                                    # includes data/snapshots/warehouse.dump
    make restore                                # loads it into your local Postgres
    make dashboard                              # Postgres + dashboard only -> http://localhost:8501

VM in VirtualBox, reached over SSH on a forwarded port? Tunnel the web ports and open http://localhost:8501 (MLflow: http://localhost:5000):
`ssh -p 2223 -L 8501:localhost:8501 -L 5000:localhost:5000 <user>@localhost` (on macOS use `-L 5001:localhost:5000`, port 5000 is taken by AirPlay).

`dashboard/app.py` is mounted into the container: edit it and refresh the browser. It already shows the probes most at
risk in the next block, predicted risk vs. actual degradation over time, and model quality vs. the persistence baseline.
Useful sources: `analytics.prediction_outcomes`, `analytics.ml_block_features`, `analytics.probe_blocks` (`make psql`).
Ideas: per-probe drill-down (RTT and loss over time), probe locations on a map (RIPE Atlas probe API: country, coordinates),
alert list with the model's precision over the last 24 h.

Final report outline (required by the course): goals; data source and probe panel; warehouse evolution V1–V5 (the "why"
comments in `sql/`); label definition and leakage fix; experiments (`dvc exp show`, MLflow); infrastructure decisions
(containers, cron, DVC on Google Drive, CLI tools); results vs. persistence; limitations.

---

## Known Limitations

* One VM runs the whole stack: when it sleeps, collection pauses (the hourly backfill fills the gap afterwards).
* The label threshold (mean + 2·std of past jitter) is a proxy for a per-probe percentile.
* Database credentials are repeated in `cron/crontab` (cron does not inherit the container environment).
* MLflow uses SQLite; fine for one team, not for concurrent writers.

## Repository Structure

    config/probes.txt            fixed probe panel (300 RIPE Atlas probe IDs)
    cron/crontab                 schedules (copied into the worker image)
    dashboard/                   Streamlit app + its Dockerfile
    data/processed/, data/snapshots/   DVC-tracked datasets and warehouse dump (*.dvc pointers in git)
    dvc.yaml, dvc.lock, params.yaml    training pipeline, its locked inputs/outputs, settings
    logs/                        pipeline.log (not in git)
    reports/                     metrics, PR curve, feature importance of the current model
    scripts/                     00_migrate … 07_db_restore, etl_cycle.sh (bash + CLI tools)
    sql/                         V1 … V5 migrations
    src/                         data.py, models.py, evaluate.py, train.py, predict.py; train_baseline.py (V3)
    Makefile                     all common commands (`make help`)
