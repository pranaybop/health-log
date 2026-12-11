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
from sklearn.base import BaseEstimator, TransformerMixin, clone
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
from ml.features import build_features, slice_recent_days

# A sleep-crash model must reach at least this cross-validated ROC AUC before the app shows
# its risk. 0.5 is a coin flip; 0.55 is a small but real edge.
MIN_USEFUL_AUC = 0.55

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


class DropAllNaNColumns(BaseEstimator, TransformerMixin):
    """Drop feature columns that are entirely NaN in the training fold.

    Prevents SimpleImputer from fabricating 0.0 for columns that are unpopulated
    in early chronological folds and avoids global pre-CV feature selection leakage.
    """

    def __init__(self, min_non_null: int = 1) -> None:
        self.min_non_null = min_non_null

    def fit(self, X: pd.DataFrame | np.ndarray, y: Any = None) -> "DropAllNaNColumns":
        if isinstance(X, pd.DataFrame):
            self.is_dataframe_ = True
            self.input_columns_ = list(X.columns)
            counts = X.notna().sum(axis=0).to_numpy()
            self.keep_mask_ = counts >= self.min_non_null
            self.keep_columns_ = [
                c for c, keep in zip(self.input_columns_, self.keep_mask_) if keep
            ]
        else:
            self.is_dataframe_ = False
            arr = np.asarray(X, dtype=float)
            counts = np.sum(~np.isnan(arr), axis=0)
            self.keep_mask_ = counts >= self.min_non_null
            self.keep_columns_ = []
        if not np.any(self.keep_mask_):
            raise ValueError("All feature columns are NaN in training fold.")
        self.keep_indices_ = np.flatnonzero(self.keep_mask_)
        return self

    def transform(self, X: pd.DataFrame | np.ndarray) -> pd.DataFrame | np.ndarray:
        if isinstance(X, pd.DataFrame):
            if self.is_dataframe_ and self.keep_columns_:
                return X[self.keep_columns_]
            return X.iloc[:, self.keep_indices_]
        arr = np.asarray(X, dtype=float)
        return arr[:, self.keep_indices_]


def _purge_train_indices(
    days: pd.Series,
    train_idx: np.ndarray,
    test_idx: np.ndarray,
    horizon: int = 1,
) -> np.ndarray:
    """Purge training rows whose target date (day + horizon) overlaps the test fold."""
    if len(train_idx) == 0 or len(test_idx) == 0:
        return train_idx
    test_start_day = days.iloc[test_idx[0]]
    cutoff = test_start_day - pd.Timedelta(days=max(1, int(horizon)))
    train_days = days.iloc[train_idx]
    return train_idx[(train_days <= cutoff).to_numpy()]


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
    horizon: int = 1,
) -> dict[str, Any]:
    sub = df.dropna(subset=[target_col]).copy()
    features = [c for c in candidate_features if c in sub.columns]
    if len(sub) < 40 or not features or not sub[features].notna().any().any():
        return {"skipped": True, "reason": f"insufficient rows ({len(sub)}) or features"}

    X = sub[features]
    y = sub[target_col].to_numpy(dtype=float)

    splits = min(n_splits, max(2, len(sub) // 25))
    tscv = TimeSeriesSplit(n_splits=splits)

    models = {
        "dummy_mean": Pipeline([("model", DummyRegressor(strategy="mean"))]),
        "ridge_linear": Pipeline([
            ("drop_all_nan", DropAllNaNColumns()),
            ("imputer", SimpleImputer(strategy="median")),
            ("scaler", StandardScaler()),
            ("model", Ridge(alpha=10.0)),
        ]),
        "hist_gbr": Pipeline([
            ("drop_all_nan", DropAllNaNColumns()),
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
        purged_train_idx = _purge_train_indices(sub["day"], train_idx, test_idx, horizon=horizon)
        if len(purged_train_idx) < 10:
            continue

        X_tr, X_te = X.iloc[purged_train_idx], X.iloc[test_idx]
        y_tr, y_te = y[purged_train_idx], y[test_idx]
        if not X_tr.notna().any().any():
            continue

        last_fold = (X_tr, y_tr, X_te, y_te)

        for name, est in models.items():
            fold_est = clone(est)
            fold_est.fit(X_tr, y_tr)
            preds = fold_est.predict(X_te)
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

    if not cv_scores["dummy_mean"]:
        return {"skipped": True, "reason": "no valid chronological fold after horizon purging"}

    summary = {
        name: {
            "mae": round(float(np.mean([f["mae"] for f in folds])), 3),
            "rmse": round(float(np.mean([f["rmse"] for f in folds])), 3),
            "r2": round(float(np.mean([f["r2"] for f in folds])), 3),
        }
        for name, folds in cv_scores.items()
        if folds
    }

    # Best model by MAE; only select a real model if it strictly beats dummy_mean
    trainable = {k: v for k, v in summary.items() if k in models}
    non_dummy = {k: v for k, v in trainable.items() if k != "dummy_mean"}
    best_non_dummy = min(non_dummy, key=lambda k: non_dummy[k]["mae"])
    if non_dummy[best_non_dummy]["mae"] < trainable["dummy_mean"]["mae"]:
        best_name = best_non_dummy
        beats_baseline = True
    else:
        best_name = "dummy_mean"
        beats_baseline = False

    # Out-of-sample permutation importance on the most recent chronological test fold
    top_features: list[dict[str, Any]] = []
    if last_fold is not None:
        X_tr, y_tr, X_te, y_te = last_fold
        perm_est = clone(models[best_name])
        perm_est.fit(X_tr, y_tr)
        perm = permutation_importance(
            perm_est, X_te, y_te, n_repeats=15, random_state=42, scoring="neg_mean_absolute_error"
        )
        order = np.argsort(perm.importances_mean)[::-1][:8]
        for idx in order:
            top_features.append({
                "feature": features[idx],
                "importance_mae": round(float(perm.importances_mean[idx]), 4),
            })

    # Refit CV-selected model on all available rows with identical hyperparameters
    best_est = clone(models[best_name])
    best_est.fit(X, y)
    if "drop_all_nan" in best_est.named_steps:
        active_features = list(best_est.named_steps["drop_all_nan"].keep_columns_)
    else:
        active_features = [c for c in features if X[c].notna().any()]

    return {
        "skipped": False,
        "rows": int(len(sub)),
        "horizon_days": int(horizon),
        "date_range": [str(sub["day"].iloc[0].date()), str(sub["day"].iloc[-1].date())],
        "splits": len(cv_scores[best_name]),
        "features": active_features,
        "model_features": features,
        "metrics_cv": summary,
        "best_model": best_name,
        "beats_baseline": beats_baseline,
        "top_features": top_features,
        "fitted_model": best_est,
    }


def _eval_classification_task(
    df: pd.DataFrame,
    target_col: str,
    candidate_features: list[str],
    n_splits: int = 5,
    horizon: int = 1,
) -> dict[str, Any]:
    sub = df.dropna(subset=[target_col]).copy()
    features = [c for c in candidate_features if c in sub.columns]
    if len(sub) < 40 or not features or sub[target_col].nunique() < 2 or not sub[features].notna().any().any():
        return {"skipped": True, "reason": f"insufficient rows ({len(sub)}) or single class"}

    X = sub[features]
    y = sub[target_col].astype(int).to_numpy()

    splits = min(n_splits, max(2, len(sub) // 25))
    tscv = TimeSeriesSplit(n_splits=splits)

    models = {
        "dummy_prior": Pipeline([("model", DummyClassifier(strategy="most_frequent"))]),
        "logistic_linear": Pipeline([
            ("drop_all_nan", DropAllNaNColumns()),
            ("imputer", SimpleImputer(strategy="median")),
            ("scaler", StandardScaler()),
            ("model", LogisticRegression(C=0.5, class_weight="balanced", max_iter=500)),
        ]),
        "hist_gbc": Pipeline([
            ("drop_all_nan", DropAllNaNColumns()),
            ("model", HistGradientBoostingClassifier(
                max_iter=150,
                max_depth=3,
                learning_rate=0.05,
                min_samples_leaf=15,
                l2_regularization=1.0,
                class_weight="balanced",
                random_state=42,
            )),
        ]),
        # Platt-scaled boosting so the reported crash probability is a calibrated rate.
        "calibrated_hist_gbc": CalibratedClassifierCV(
            estimator=Pipeline([
                ("drop_all_nan", DropAllNaNColumns()),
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
        purged_train_idx = _purge_train_indices(sub["day"], train_idx, test_idx, horizon=horizon)
        if len(purged_train_idx) < 10:
            continue

        X_tr, X_te = X.iloc[purged_train_idx], X.iloc[test_idx]
        y_tr, y_te = y[purged_train_idx], y[test_idx]
        if len(np.unique(y_tr)) < 2 or len(np.unique(y_te)) < 2:
            continue
        if not X_tr.notna().any().any():
            continue

        last_fold = (X_tr, y_tr, X_te, y_te)
        for name, est in models.items():
            # Platt scaling needs at least 3 examples of each class in the training fold.
            if isinstance(est, CalibratedClassifierCV) and np.bincount(y_tr).min() < 3:
                continue
            fold_est = clone(est)
            fold_est.fit(X_tr, y_tr)
            preds = fold_est.predict(X_te)
            proba = fold_est.predict_proba(X_te)[:, 1]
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

    non_dummy = {k: v for k, v in summary.items() if k != "dummy_prior"}
    best_non_dummy = max(non_dummy, key=lambda k: non_dummy[k]["roc_auc"])
    best_auc = non_dummy[best_non_dummy]["roc_auc"]
    # Beating the always-"no" guess isn't enough: an AUC near 0.5 is a coin flip, and a
    # coin-flip "61% high risk" on the app reads like real news. Require a useful edge.
    if best_auc > summary["dummy_prior"]["roc_auc"] and best_auc >= MIN_USEFUL_AUC:
        best_name = best_non_dummy
        beats_baseline = True
    else:
        best_name = "dummy_prior"
        beats_baseline = False

    top_features: list[dict[str, Any]] = []
    if last_fold is not None:
        X_tr, y_tr, X_te, y_te = last_fold
        perm_est = clone(models[best_name])
        perm_est.fit(X_tr, y_tr)
        perm = permutation_importance(
            perm_est, X_te, y_te, n_repeats=15, random_state=42, scoring="roc_auc"
        )
        order = np.argsort(perm.importances_mean)[::-1][:8]
        for idx in order:
            top_features.append({
                "feature": features[idx],
                "importance_auc": round(float(perm.importances_mean[idx]), 4),
            })

    best_est = clone(models[best_name])
    best_est.fit(X, y)
    if "drop_all_nan" in getattr(best_est, "named_steps", {}):
        active_features = list(best_est.named_steps["drop_all_nan"].keep_columns_)
    else:
        active_features = [c for c in features if X[c].notna().any()]

    return {
        "skipped": False,
        "rows": int(len(sub)),
        "horizon_days": int(horizon),
        "positive_rate": round(float(y.mean()), 3),
        "date_range": [str(sub["day"].iloc[0].date()), str(sub["day"].iloc[-1].date())],
        "splits": len(cv_scores[best_name]),
        "features": active_features,
        "model_features": features,
        "metrics_cv": summary,
        "best_model": best_name,
        "beats_baseline": beats_baseline,
        "min_useful_auc": MIN_USEFUL_AUC,
        "top_features": top_features,
        "fitted_model": best_est,
    }


def run_training(
    raw_df: pd.DataFrame,
    out_dir: Path | None = None,
    days: int | None = None,
) -> dict[str, Any]:
    """Run all 3 leakage-free ML tasks and optionally persist fitted models + report."""
    feat_df = slice_recent_days(build_features(raw_df), days)

    results = {
        "next_day_hrv": _eval_regression_task(
            feat_df, "target_next_day_hrv_delta", HRV_FEATURES, persistence_col="hrv_delta_vs_28d", horizon=1
        ),
        "sleep_crash_next_day": _eval_classification_task(
            feat_df, "target_sleep_crash_next_day", SLEEP_CRASH_FEATURES, horizon=1
        ),
        "weight_delta_7d": _eval_regression_task(
            feat_df, "target_weight_delta_7d", WEIGHT_DELTA_FEATURES, horizon=7
        ),
    }

    clean_report: dict[str, Any] = {}
    fitted_models: dict[str, dict[str, Any]] = {}
    for task_name, res in results.items():
        model = res.pop("fitted_model", None)
        model_features = res.pop("model_features", None)
        clean_report[task_name] = res
        if model is not None:
            fitted_models[task_name] = {
                "model": model,
                "features": model_features or res.get("features", []),
                "active_features": res.get("features", []),
                "best_model": res.get("best_model"),
                "beats_baseline": bool(res.get("beats_baseline", False)),
            }
            if out_dir is not None:
                out_dir.mkdir(parents=True, exist_ok=True)
                joblib.dump(model, out_dir / f"{task_name}.joblib")

    if out_dir is not None:
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / "report.json").write_text(json.dumps(clean_report, indent=2), encoding="utf-8")

    clean_report["_fitted_models"] = fitted_models
    return clean_report


def main() -> None:
    ap = argparse.ArgumentParser(description="Train leakage-free personal health ML models.")
    ap.add_argument("--input", type=str, default=None, help="Path to CSV or JSON export of log.ml_daily_features")
    ap.add_argument("--out-dir", type=str, default="ml/artifacts", help="Directory to save models and report.json")
    ap.add_argument("--days", type=int, default=None, help="Optional: limit to most recent N calendar days after feature warmup")
    args = ap.parse_args()

    raw_df = load_from_file(args.input) if args.input else load_from_postgres()
    report = run_training(raw_df, out_dir=Path(args.out_dir), days=args.days)
    printable = {k: v for k, v in report.items() if k != "_fitted_models"}
    print(json.dumps(printable, indent=2))


if __name__ == "__main__":
    main()
