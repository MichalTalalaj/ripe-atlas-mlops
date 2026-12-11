"""Train a next-block degradation model, evaluate it, save outputs for DVC and log the run to MLflow.

Run through DVC (`dvc repro` / `dvc exp run`) so data, params and code versions are recorded in dvc.lock.
"""
import json
import os
from pathlib import Path

import joblib
import mlflow
import pandas as pd
import yaml

from data import TARGET, load_dataset, time_split
from evaluate import choose_threshold, evaluate, pr_curve_table
from models import build_model

ROOT = Path(__file__).resolve().parents[1]
MODEL_PATH = ROOT / "models" / "model.pkl"
REPORTS = ROOT / "reports"


def flatten(d: dict, prefix: str = "") -> dict:
    out = {}
    for k, v in d.items():
        key = f"{prefix}{k}"
        if isinstance(v, dict):
            out.update(flatten(v, f"{key}."))
        elif not isinstance(v, list):
            out[key] = v
    return out


def feature_importance(model, n_features: int):
    """Importance per feature for any model type (NaN if the model does not expose one)."""
    if hasattr(model, "get_feature_importance"):        # CatBoost
        return model.get_feature_importance()
    if hasattr(model, "feature_importances_"):          # LightGBM, XGBoost, random forest, ...
        return model.feature_importances_
    last_step = model[-1] if hasattr(model, "steps") else model
    if hasattr(last_step, "coef_"):                     # linear models: |coefficient| on scaled features
        return abs(last_step.coef_[0])
    return [float("nan")] * n_features


def main():
    os.chdir(ROOT)
    params = yaml.safe_load(open("params.yaml"))
    features = params["features"]

    df = load_dataset(params["data"])
    train, valid, test = time_split(df, params["data"])
    print(f"train {len(train)} | valid {len(valid)} | test {len(test)} rows; "
          f"test period {test['block_start'].min()} .. {test['block_start'].max()}")

    X = lambda part: part[features].astype(float)
    model = build_model(params["model"])
    model.fit(X(train), train[TARGET])

    threshold = choose_threshold(valid[TARGET], model.predict_proba(X(valid))[:, 1], params["threshold"])
    p_test = model.predict_proba(X(test))[:, 1]
    metrics = evaluate(test[TARGET], p_test, threshold, persistence_pred=test["is_degraded"])
    metrics.update({"train_rows": len(train), "valid_rows": len(valid), "test_rows": len(test)})

    # Outputs tracked by DVC
    MODEL_PATH.parent.mkdir(exist_ok=True)
    REPORTS.mkdir(exist_ok=True)
    joblib.dump({"model": model, "features": features, "threshold": threshold}, MODEL_PATH)
    json.dump(metrics, open(REPORTS / "metrics.json", "w"), indent=2)
    pr_curve_table(test[TARGET], p_test).to_csv(REPORTS / "pr_curve.csv", index=False)
    (pd.DataFrame({"feature": features, "importance": feature_importance(model, len(features))})
     .sort_values("importance", ascending=False)
     .to_csv(REPORTS / "feature_importance.csv", index=False))

    # Experiment tracking (MLFLOW_TRACKING_URI is set in docker-compose; without it runs go to ./mlruns)
    mlflow.set_experiment(params["mlflow"]["experiment"])
    with mlflow.start_run(run_name=params["model"]["name"]):
        mlflow.log_params({k: v for k, v in flatten(params).items() if not k.startswith("mlflow.")})
        mlflow.log_param("features", ",".join(features))
        mlflow.log_metrics(metrics)
        mlflow.log_artifact(str(MODEL_PATH))
        for f in REPORTS.glob("*"):
            mlflow.log_artifact(str(f), artifact_path="reports")

    print(json.dumps(metrics, indent=2))


if __name__ == "__main__":
    main()
