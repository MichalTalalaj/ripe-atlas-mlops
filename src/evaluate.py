"""Shared evaluation, so every model is compared the same way."""
import numpy as np
import pandas as pd
from sklearn.metrics import (average_precision_score, f1_score, precision_recall_curve,
                             precision_score, recall_score, roc_auc_score)


def choose_threshold(y_valid, p_valid, cfg: dict) -> float:
    """Decision threshold chosen on the validation period only (never on test)."""
    if cfg["strategy"] == "fixed":
        return float(cfg["fixed"])
    if cfg["strategy"] == "max_f1":
        precision, recall, thresholds = precision_recall_curve(y_valid, p_valid)
        f1 = 2 * precision * recall / np.clip(precision + recall, 1e-12, None)
        return float(thresholds[np.argmax(f1[:-1])])
    raise ValueError(f"Unknown threshold strategy: {cfg['strategy']}")


def classification_metrics(y_true, y_pred) -> dict:
    return {
        "precision": float(precision_score(y_true, y_pred, zero_division=0)),
        "recall": float(recall_score(y_true, y_pred, zero_division=0)),
        "f1": float(f1_score(y_true, y_pred, zero_division=0)),
    }


def evaluate(y_test, p_test, threshold: float, persistence_pred) -> dict:
    """Model metrics on test + the persistence baseline ("next block = current block") for comparison."""
    metrics = {
        "positive_rate": float(np.mean(y_test)),
        "roc_auc": float(roc_auc_score(y_test, p_test)),
        "pr_auc": float(average_precision_score(y_test, p_test)),
        "threshold": threshold,
        **classification_metrics(y_test, (p_test >= threshold).astype(int)),
    }
    metrics.update({f"persistence_{k}": v
                    for k, v in classification_metrics(y_test, persistence_pred).items()})
    return metrics


def pr_curve_table(y_test, p_test, max_points: int = 200) -> pd.DataFrame:
    precision, recall, _ = precision_recall_curve(y_test, p_test)
    curve = pd.DataFrame({"recall": recall, "precision": precision})
    step = max(1, len(curve) // max_points)
    return curve.iloc[::step].reset_index(drop=True)
