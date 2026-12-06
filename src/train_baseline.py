import os
import pandas as pd
import mlflow
import mlflow.catboost
from catboost import CatBoostClassifier
from sklearn.metrics import roc_auc_score, f1_score, precision_score, recall_score

def main():
    # connect to the ML flow tracking server  and select the experiment
    tracking_uri = os.environ.get("MLFLOW_TRACKING_URI", "http://mlflow:5000")
    mlflow.set_tracking_uri(tracking_uri)
    mlflow.set_experiment("ripe_network_degradation")

    # Load the exported Parquet dataset
    dataset_path = "/app/data/processed/ml_dataset.parquet"
    df = pd.read_parquet(dataset_path)

    # Sort chronologcally and take latest 50k rows to reduce training time
    df = df.sort_values("measured_at").tail(50000).reset_index(drop=True)

    # Define input features, categorical columns and target label
    features = [
        "prb_id",
        "dst_addr",
        "hour_of_day",
        "day_of_week",
        "rtt_min",
        "probe_baseline_rtt",
        "rtt_ratio_to_baseline"
    ]
    cat_features = ["prb_id", "dst_addr"]
    target = "is_degraded"

    # Ensure categorical features are strings for CatBoost
    df["prb_id"] = df["prb_id"].astype(str)
    df["dst_addr"] = df["dst_addr"].fillna("unknown").astype(str)

    # Split chronologically 80/20
    split_idx = int(len(df) * 0.8)
    train_df = df.iloc[:split_idx]
    test_df = df.iloc[split_idx:]

    X_train, y_train = train_df[features], train_df[target]
    X_test, y_test = test_df[features], test_df[target]

    # Baseline CatBoost hyperparameters (with balanced weights)
    params = {
        "iterations": 100,
        "learning_rate": 0.1,
        "depth": 6,
        "auto_class_weights": "Balanced",
        "random_seed": 42,
        "verbose": 50
    }

    # Start an MLflow run to log parameters, train the model and record evaluation metrics
    with mlflow.start_run(run_name="catboost_baseline_v1"):
        mlflow.log_params(params)
        mlflow.log_param("train_rows", len(X_train))
        mlflow.log_param("test_rows", len(X_test))

        model = CatBoostClassifier(**params)
        model.fit(X_train, y_train, cat_features=cat_features, eval_set=(X_test, y_test))

        preds = model.predict(X_test)
        probs = model.predict_proba(X_test)[:, 1]

        metrics = {
            "roc_auc": float(roc_auc_score(y_test, probs)),
            "f1_score": float(f1_score(y_test, preds)),
            "precision": float(precision_score(y_test, preds)),
            "recall": float(recall_score(y_test, preds))
        }
        mlflow.log_metrics(metrics)
        mlflow.catboost.log_model(model, artifact_path="model")

        print("=== WYNIKI BASELINE CATBOOST ===")
        for k, v in metrics.items():
            print(f"{k}: {v:.4f}")

if __name__ == "__main__":
    main()
