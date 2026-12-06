#!/usr/bin/env python3
"""Train and compare leakage-free ML models on daily health telemetry.

Compares 3 tiers on strictly chronological TimeSeriesSplit folds:
  1. Dumb Baseline (Dummy / Persistence) — the bar any real model must beat
  2. Linear Model (Ridge / LogisticRegression) — interpretable weights
  3. Tree Ensemble (HistGradientBoosting) — non-linear patterns & missing-value handling

Usage:
    python3 -m ml.train --input data/ml_daily_features.json
    python3 -m ml.train  # reads from SUPABASE_DB_URL
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

import joblib
import numpy as np
import pandas as pd
from sklearn.calibration import CalibratedClassifierCV
from sklearn.dummy import DummyClassifier, DummyRegressor
from sklearn.ensemble import HistGradientBoostingClassifier, HistGradientBoostingRegressor
from sklearn.impute import SimpleImputer
from sklearn.inspection import permutation_importance
from sklearn.linear_model import LogisticRegression, Ridge
from sklearn.metrics import (
    accuracy_score,
    brier_score_loss,
    mean_absolute_error,
    mean_squared_error,
    r2_score,
    roc_auc_score,
)
from sklearn.model_selection import TimeSeriesSplit
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

from ml.data_loader import load_from_file, load_from_postgres
from ml.features import build_features

HRV_FEATURES = [
    "hrv_delta_vs_28d",
    "rhr_delta_vs_28d",
    "resting_hr",
    "sleep_hours",
    "sleep_debt_7d",
    "active_kcal",
    "training_load_ewm7",
    "temp_mean_f",
    "dow_sin",
    "dow_cos",
]

SLEEP_CRASH_FEATURES = [
    "active_kcal",
    "hrv_ms",
    "hrv_delta_vs_28d",
    "sleep_hours",
    "sleep_28d_mean",
    "sleep_debt_7d",
    "resting_hr",
    "rhr_delta_vs_28d",
    "temp_mean_f",
    "is_thu_fri",
    "dow_sin",
    "dow_cos",
]

WEIGHT_DELTA_FEATURES = [
    "weight_trend_28d",
    "steps",
    "steps_7d_mean",
    "steps_ratio_7_28",
    "active_kcal",
    "active_kcal_7d_mean",
    "sleep_hours",
    "sleep_7d_mean",
    "training_load_ewm7",
    "training_load_ratio",
    "resting_hr",
    "hrv_7d_mean",
    "dow_sin",
    "dow_cos",
    "est_serum_mg",
    "meal_calories",
    "meal_protein_g",
]


def _usable_features(df: pd.DataFrame, candidates: list[str], min_non_null_ratio: float = 0.05) -> list[str]:
    """Keep features that have enough non-null observations to be informative."""
    usable = []
    n = len(df)
    for col in candidates:
        if col in df.columns and df[col].notna().sum() >= max(5, int(n * min_non_null_ratio)):
            usable.append(col)
    return usable


def _eval_regression_task(
    df: pd.DataFrame,
    target_col: str,
    candidate_features: list[str],
    persistence_col: str | None = None,
    n_splits: int = 5,
) -> dict[str, Any]:
    sub = df.dropna(subset=[target_col]).copy()
    features = _usable_features(sub, candidate_features)
    if len(sub) < 40 or not features:
        return {"skipped": True, "reason": f"insufficient rows ({len(sub)}) or features"}

    X = sub[features]
    y = sub[target_col].to_numpy(dtype=float)

    splits = min(n_splits, max(2, len(sub) // 25))
    tscv = TimeSeriesSplit(n_splits=splits)

    models = {
        "dummy_mean": Pipeline([("model", DummyRegressor(strategy="mean"))]),
        "ridge_linear": Pipeline([
            ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
            ("scaler", StandardScaler()),
            ("model", Ridge(alpha=10.0)),
        ]),
        "hist_gbr": Pipeline([
            ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
            ("model", HistGradientBoostingRegressor(
                max_iter=150,
                max_depth=3,
                learning_rate=0.05,
                min_samples_leaf=15,
                l2_regularization=1.0,
                random_state=42,
            )),
        ]),
    }

    cv_scores: dict[str, list[dict[str, float]]] = {name: [] for name in models}
    if persistence_col and persistence_col in sub.columns:
        cv_scores["persistence_today"] = []

    last_fold: tuple[pd.DataFrame, np.ndarray, pd.DataFrame, np.ndarray] | None = None

    for train_idx, test_idx in tscv.split(X):
        X_tr, X_te = X.iloc[train_idx], X.iloc[test_idx]
        y_tr, y_te = y[train_idx], y[test_idx]
        last_fold = (X_tr, y_tr, X_te, y_te)

        for name, est in models.items():
            est.fit(X_tr, y_tr)
            preds = est.predict(X_te)
            cv_scores[name].append({
                "mae": float(mean_absolute_error(y_te, preds)),
                "rmse": float(np.sqrt(mean_squared_error(y_te, preds))),
                "r2": float(r2_score(y_te, preds)),
            })

        if persistence_col and persistence_col in sub.columns:
            p_preds = sub[persistence_col].iloc[test_idx].fillna(np.nanmedian(y_tr)).to_numpy(dtype=float)
            cv_scores["persistence_today"].append({
                "mae": float(mean_absolute_error(y_te, p_preds)),
                "rmse": float(np.sqrt(mean_squared_error(y_te, p_preds))),
                "r2": float(r2_score(y_te, p_preds)),
            })

    summary = {
        name: {
            "mae": round(float(np.mean([f["mae"] for f in folds])), 3),
            "rmse": round(float(np.mean([f["rmse"] for f in folds])), 3),
            "r2": round(float(np.mean([f["r2"] for f in folds])), 3),
        }
        for name, folds in cv_scores.items()
    }

    # Best model by MAE
    trainable = {k: v for k, v in summary.items() if k in models}
    best_name = min(trainable, key=lambda k: trainable[k]["mae"])
    best_est = models[best_name]

    # Out-of-sample permutation importance on the most recent chronological test fold
    top_features: list[dict[str, Any]] = []
    if last_fold is not None:
        X_tr, y_tr, X_te, y_te = last_fold
        best_est.fit(X_tr, y_tr)
        perm = permutation_importance(
            best_est, X_te, y_te, n_repeats=15, random_state=42, scoring="neg_mean_absolute_error"
        )
        order = np.argsort(perm.importances_mean)[::-1][:8]
        for idx in order:
            top_features.append({
                "feature": features[idx],
                "importance_mae": round(float(perm.importances_mean[idx]), 4),
            })

    # Refit best model on all available rows for persistence
    best_est.fit(X, y)

    return {
        "skipped": False,
        "rows": int(len(sub)),
        "date_range": [str(sub["day"].iloc[0].date()), str(sub["day"].iloc[-1].date())],
        "splits": splits,
        "features": features,
        "metrics_cv": summary,
        "best_model": best_name,
        "top_features": top_features,
        "fitted_model": best_est,
    }


def _eval_classification_task(
    df: pd.DataFrame,
    target_col: str,
    candidate_features: list[str],
    n_splits: int = 5,
) -> dict[str, Any]:
    sub = df.dropna(subset=[target_col]).copy()
    features = _usable_features(sub, candidate_features)
    if len(sub) < 40 or not features or sub[target_col].nunique() < 2:
        return {"skipped": True, "reason": f"insufficient rows ({len(sub)}) or single class"}

    X = sub[features]
    y = sub[target_col].astype(int).to_numpy()

    splits = min(n_splits, max(2, len(sub) // 25))
    tscv = TimeSeriesSplit(n_splits=splits)

    models = {
        "dummy_prior": Pipeline([("model", DummyClassifier(strategy="most_frequent"))]),
        "logistic_linear": Pipeline([
            ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
            ("scaler", StandardScaler()),
            ("model", LogisticRegression(C=0.5, class_weight="balanced", max_iter=500)),
        ]),
        "hist_gbc": Pipeline([
            ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
            ("model", HistGradientBoostingClassifier(
                max_iter=150,
                max_depth=3,
                learning_rate=0.05,
                min_samples_leaf=15,
                l2_regularization=1.0,
                random_state=42,
            )),
        ]),
        "calibrated_hist_gbc": CalibratedClassifierCV(
            estimator=Pipeline([
                ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
                ("model", HistGradientBoostingClassifier(
                    max_iter=150,
                    max_depth=3,
                    learning_rate=0.05,
                    min_samples_leaf=15,
                    l2_regularization=1.0,
                    random_state=42,
                )),
            ]),
            method="sigmoid",
            cv=3,
        ),
    }

    cv_scores: dict[str, list[dict[str, float]]] = {name: [] for name in models}
    last_fold: tuple[pd.DataFrame, np.ndarray, pd.DataFrame, np.ndarray] | None = None

    for train_idx, test_idx in tscv.split(X):
        X_tr, X_te = X.iloc[train_idx], X.iloc[test_idx]
        y_tr, y_te = y[train_idx], y[test_idx]
        if len(np.unique(y_tr)) < 2 or len(np.unique(y_te)) < 2:
            continue
        last_fold = (X_tr, y_tr, X_te, y_te)
        for name, est in models.items():
            est.fit(X_tr, y_tr)
            preds = est.predict(X_te)
            proba = est.predict_proba(X_te)[:, 1]
            cv_scores[name].append({
                "roc_auc": float(roc_auc_score(y_te, proba)),
                "brier": float(brier_score_loss(y_te, proba)),
                "accuracy": float(accuracy_score(y_te, preds)),
            })

    if not any(cv_scores.values()):
        return {"skipped": True, "reason": "no valid chronological fold with both classes"}

    summary = {
        name: {
            "roc_auc": round(float(np.mean([f["roc_auc"] for f in folds])), 3),
            "brier": round(float(np.mean([f["brier"] for f in folds])), 3),
            "accuracy": round(float(np.mean([f["accuracy"] for f in folds])), 3),
        }
        for name, folds in cv_scores.items()
        if folds
    }

    best_name = max(summary, key=lambda k: summary[k]["roc_auc"])
    best_est = models[best_name]

    top_features: list[dict[str, Any]] = []
    if last_fold is not None:
        X_tr, y_tr, X_te, y_te = last_fold
        best_est.fit(X_tr, y_tr)
        perm = permutation_importance(
            best_est, X_te, y_te, n_repeats=15, random_state=42, scoring="roc_auc"
        )
        order = np.argsort(perm.importances_mean)[::-1][:8]
        for idx in order:
            top_features.append({
                "feature": features[idx],
                "importance_auc": round(float(perm.importances_mean[idx]), 4),
            })

    best_est.fit(X, y)

    return {
        "skipped": False,
        "rows": int(len(sub)),
        "positive_rate": round(float(y.mean()), 3),
        "date_range": [str(sub["day"].iloc[0].date()), str(sub["day"].iloc[-1].date())],
        "splits": len(cv_scores[best_name]),
        "features": features,
        "metrics_cv": summary,
        "best_model": best_name,
        "top_features": top_features,
        "fitted_model": best_est,
    }


def run_training(raw_df: pd.DataFrame, out_dir: Path | None = None) -> dict[str, Any]:
    """Run all 3 leakage-free ML tasks and optionally persist fitted models + report."""
    feat_df = build_features(raw_df)

    results = {
        "next_day_hrv": _eval_regression_task(
            feat_df, "target_next_day_hrv_delta", HRV_FEATURES, persistence_col="hrv_delta_vs_28d"
        ),
        "sleep_crash_next_day": _eval_classification_task(
            feat_df, "target_sleep_crash_next_day", SLEEP_CRASH_FEATURES
        ),
        "weight_delta_7d": _eval_regression_task(
            feat_df, "target_weight_delta_7d", WEIGHT_DELTA_FEATURES
        ),
    }

    clean_report: dict[str, Any] = {}
    for task_name, res in results.items():
        model = res.pop("fitted_model", None)
        clean_report[task_name] = res
        if out_dir is not None and model is not None:
            out_dir.mkdir(parents=True, exist_ok=True)
            joblib.dump(model, out_dir / f"{task_name}.joblib")

    if out_dir is not None:
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / "report.json").write_text(json.dumps(clean_report, indent=2), encoding="utf-8")

    return clean_report


def main() -> None:
    ap = argparse.ArgumentParser(description="Train leakage-free personal health ML models.")
    ap.add_argument("--input", type=str, default=None, help="Path to CSV or JSON export of log.ml_daily_features")
    ap.add_argument("--out-dir", type=str, default="ml/artifacts", help="Directory to save models and report.json")
    ap.add_argument("--days", type=int, default=None, help="Optional: limit to most recent N days")
    args = ap.parse_args()

    raw_df = load_from_file(args.input) if args.input else load_from_postgres()
    if args.days:
        raw_df = raw_df.tail(args.days).reset_index(drop=True)

    report = run_training(raw_df, out_dir=Path(args.out_dir))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
