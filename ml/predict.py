#!/usr/bin/env python3
"""Generate tomorrow's live forecast, plain-English drivers, and verified personal patterns.

Outputs JSON or a Postgres UPSERT for log.ml_predictions so the Log iOS app can
render predictions and discovered patterns natively.

Usage:
    python3 -m ml.predict --input data/ml_daily_features.json --sql
    python3 -m ml.predict --days 365 --json
"""

from __future__ import annotations

import argparse
import json
import math
import os
from typing import Any

import numpy as np
import pandas as pd

from ml.data_loader import load_from_file, load_from_postgres
from ml.explore import top_correlations
from ml.features import build_features, slice_recent_days
from ml.train import run_training

SIGNAL_LABELS: dict[str, str] = {
    "late_meeting_minutes": "Late meetings (after 5 PM)",
    "meeting_minutes": "Daily meeting load",
    "resting_hr": "Resting heart rate",
    "rhr_7d_mean": "7-day resting HR",
    "rhr_delta_vs_28d": "Resting HR vs. 28d baseline",
    "hrv_ms": "HRV",
    "hrv_7d_mean": "7-day HRV",
    "hrv_28d_mean": "28-day HRV",
    "hrv_delta_vs_28d": "HRV vs. 28d baseline",
    "temp_mean_f": "Ambient temperature",
    "humidity_mean_pct": "Humidity",
    "pressure_delta_24h_hpa": "24h barometric pressure shift",
    "training_load_ewm7": "7-day training load",
    "training_load_ratio": "Training load ratio (ACWR)",
    "recovery_zscore": "Recovery z-score",
    "sleep_hours": "Sleep duration",
    "sleep_7d_mean": "7-day sleep average",
    "sleep_28d_mean": "28-day sleep average",
    "sleep_debt_7d": "7-day sleep debt",
    "steps": "Daily steps",
    "steps_7d_mean": "7-day steps",
    "steps_ratio_7_28": "Steps ratio (7d vs. 28d)",
    "active_kcal": "Active calories burned",
    "active_kcal_7d_mean": "7-day active calories",
    "weight_trend_28d": "28-day weight trend",
    "est_serum_mg": "GLP-1 estimated serum level",
    "days_since_last_dose": "Days since GLP-1 dose",
    "eating_window_hours": "Eating window",
    "late_calories": "Late-night calories (after 9 PM)",
    "meal_calories": "Daily calories",
    "meal_protein_g": "Daily protein",
    "is_weekend": "Weekend schedule",
    "is_thu_fri": "Late-week schedule (Thu–Fri)",
}

SIGNAL_UNITS: dict[str, tuple[str, int]] = {
    "hrv_ms": ("ms", 0),
    "hrv_7d_mean": ("ms", 0),
    "hrv_28d_mean": ("ms", 0),
    "hrv_delta_vs_28d": ("ms", 1),
    "resting_hr": ("bpm", 0),
    "rhr_7d_mean": ("bpm", 1),
    "rhr_delta_vs_28d": ("bpm", 1),
    "sleep_hours": ("h", 1),
    "sleep_7d_mean": ("h", 1),
    "sleep_28d_mean": ("h", 1),
    "sleep_debt_7d": ("h", 1),
    "steps": ("steps", 0),
    "steps_7d_mean": ("steps", 0),
    "active_kcal": ("kcal", 0),
    "active_kcal_7d_mean": ("kcal", 0),
    "meeting_minutes": ("min", 0),
    "late_meeting_minutes": ("min", 0),
    "temp_mean_f": ("°F", 0),
    "pressure_delta_24h_hpa": ("hPa", 1),
    "est_serum_mg": ("mg", 2),
    "meal_calories": ("kcal", 0),
    "meal_protein_g": ("g", 0),
    "weight_trend_28d": ("lb/day", 2),
    "recovery_zscore": ("σ", 2),
    "training_load_ewm7": ("load", 1),
    "training_load_ratio": ("×", 2),
    "steps_ratio_7_28": ("×", 2),
}

# Features where higher values generally indicate better physiological recovery/state
HIGHER_IS_BETTER: set[str] = {
    "hrv_ms",
    "hrv_7d_mean",
    "hrv_28d_mean",
    "hrv_delta_vs_28d",
    "sleep_hours",
    "sleep_7d_mean",
    "sleep_28d_mean",
    "recovery_zscore",
    "steps",
    "steps_7d_mean",
    "meal_protein_g",
}

# Features where higher values generally warrant recovery/schedule caution
HIGHER_IS_CAUTION: set[str] = {
    "resting_hr",
    "rhr_7d_mean",
    "rhr_delta_vs_28d",
    "sleep_debt_7d",
    "late_meeting_minutes",
    "meeting_minutes",
    "training_load_ratio",
    "late_calories",
}

TASK_DRIVER_LABELS: dict[str, str] = {
    "next_day_hrv": "next-day HRV",
    "sleep_crash_next_day": "sleep-crash risk",
    "weight_delta_7d": "7-day weight trend",
}

TARGET_LABELS: dict[str, str] = {
    "target_next_day_hrv": "next-day HRV",
    "target_next_day_sleep": "next-day sleep",
    "target_weight_delta_7d": "7-day weight change",
}

SELF_PERSISTENCE_EXCLUSIONS: dict[str, set[str]] = {
    "target_next_day_hrv": {"hrv_ms", "hrv_delta_vs_28d", "hrv_7d_mean", "hrv_28d_mean"},
    "target_next_day_sleep": {
        "sleep_hours",
        "sleep_debt_7d",
        "sleep_baseline_7d",
        "sleep_7d_mean",
        "sleep_28d_mean",
        "sleep_delta_vs_28d",
    },
}

SKIP_DRIVER_FEATURES: set[str] = {"dow_sin", "dow_cos"}


def _finite(val: Any) -> float | None:
    if val is None or isinstance(val, bool):
        return None
    try:
        if pd.isna(val):
            return None
        f = float(val)
    except (TypeError, ValueError):
        return None
    return f if math.isfinite(f) else None


def _sanitize_json(obj: Any) -> Any:
    """Recursively convert numpy scalars and replace non-finite floats with None."""
    if obj is None or isinstance(obj, (str, bool)):
        return obj
    if isinstance(obj, (np.bool_,)):
        return bool(obj)
    if isinstance(obj, (int, np.integer)):
        return int(obj)
    if isinstance(obj, (float, np.floating)):
        f = float(obj)
        return f if math.isfinite(f) else None
    if isinstance(obj, dict):
        return {str(k): _sanitize_json(v) for k, v in obj.items()}
    if isinstance(obj, (list, tuple)):
        return [_sanitize_json(v) for v in obj]
    return obj


def _format_feature_value(feat: str, val: float) -> str:
    unit, digits = SIGNAL_UNITS.get(feat, ("", 2))
    formatted = f"{val:.{digits}f}" if digits > 0 else f"{int(round(val))}"
    if not unit:
        return formatted
    if unit in ("°F", "σ", "×"):
        return f"{formatted}{unit}"
    return f"{formatted} {unit}"


def _driver_direction(feat: str, z_score: float) -> str:
    if abs(z_score) < 0.35:
        return "neutral"
    if feat in HIGHER_IS_BETTER:
        return "positive" if z_score > 0 else "caution"
    if feat in HIGHER_IS_CAUTION:
        return "caution" if z_score > 0 else "positive"
    return "caution" if abs(z_score) >= 1.25 else "neutral"


def _build_drivers(
    feat_df: pd.DataFrame,
    cv_report: dict[str, Any],
) -> list[dict[str, str]]:
    """Build up to 4 drivers grounded in CV-selected model importances and today's deviations."""
    if feat_df.empty:
        return []

    latest = feat_df.iloc[-1]
    hist = feat_df.tail(90)

    # Aggregate normalized permutation importances from CV-selected models
    ranked: dict[str, dict[str, Any]] = {}
    for task_name in ("next_day_hrv", "sleep_crash_next_day", "weight_delta_7d"):
        task_res = cv_report.get(task_name)
        if not isinstance(task_res, dict) or task_res.get("skipped"):
            continue
        if not task_res.get("beats_baseline", False):
            continue
        top_feats = task_res.get("top_features") or []
        raw_imps = [
            max(0.0, float(item.get("importance_mae", item.get("importance_auc", 0.0))))
            for item in top_feats
        ]
        max_imp = max(raw_imps, default=0.0)
        if max_imp <= 0.0:
            continue

        for item, imp in zip(top_feats, raw_imps):
            feat = str(item.get("feature", ""))
            if not feat or feat in SKIP_DRIVER_FEATURES or imp <= 0.0:
                continue
            val = _finite(latest.get(feat))
            if val is None or feat not in hist.columns:
                continue
            col_vals = hist[feat].dropna()
            if len(col_vals) < 5:
                continue
            mean_val = _finite(col_vals.mean())
            std_val = _finite(col_vals.std())
            if mean_val is None or std_val is None or std_val <= 1e-9:
                continue
            z = (val - mean_val) / std_val
            norm_imp = imp / max_imp
            # Combine model importance with today's standardized departure from baseline
            score = norm_imp * (0.5 + min(3.0, abs(z)))
            prev = ranked.get(feat)
            if prev is None or score > prev["score"]:
                ranked[feat] = {
                    "feature": feat,
                    "score": score,
                    "val": val,
                    "mean": mean_val,
                    "z": z,
                    "task": task_name,
                    "from_model": True,
                }

    # Fallback when no model beat baseline: highlight largest observed z-score departures
    if not ranked:
        fallback_cols = [
            "hrv_ms",
            "sleep_hours",
            "sleep_debt_7d",
            "resting_hr",
            "active_kcal",
            "steps",
            "late_meeting_minutes",
            "meeting_minutes",
            "training_load_ratio",
            "temp_mean_f",
            "pressure_delta_24h_hpa",
        ]
        for feat in fallback_cols:
            if feat not in hist.columns:
                continue
            val = _finite(latest.get(feat))
            if val is None:
                continue
            col_vals = hist[feat].dropna()
            if len(col_vals) < 5:
                continue
            mean_val = _finite(col_vals.mean())
            std_val = _finite(col_vals.std())
            if mean_val is None or std_val is None or std_val <= 1e-9:
                continue
            z = (val - mean_val) / std_val
            if abs(z) >= 1.0:
                ranked[feat] = {
                    "feature": feat,
                    "score": abs(z),
                    "val": val,
                    "mean": mean_val,
                    "z": z,
                    "task": None,
                    "from_model": False,
                }

    ordered = sorted(ranked.values(), key=lambda x: x["score"], reverse=True)
    drivers: list[dict[str, str]] = []
    for item in ordered[:4]:
        feat = item["feature"]
        val = item["val"]
        mean_val = item["mean"]
        z = item["z"]
        label = SIGNAL_LABELS.get(feat, feat.replace("_", " ").capitalize())
        val_str = _format_feature_value(feat, val)
        mean_str = _format_feature_value(feat, mean_val)
        sign = "+" if z >= 0 else ""
        if item["from_model"] and item["task"] in TASK_DRIVER_LABELS:
            task_label = TASK_DRIVER_LABELS[item["task"]]
            detail = (
                f"{val_str} today vs. {mean_str} baseline ({sign}{z:.1f}σ) — "
                f"top {task_label} model driver."
            )
        else:
            detail = f"{val_str} today vs. {mean_str} recent baseline ({sign}{z:.1f}σ)."
        drivers.append({
            "label": label,
            "direction": _driver_direction(feat, z),
            "detail": detail,
        })

    return drivers


def _benjamini_hochberg(p_values: list[float]) -> list[float]:
    """Compute Benjamini-Hochberg FDR-adjusted q-values preserving input order."""
    m = len(p_values)
    if m == 0:
        return []
    indexed = sorted(enumerate(p_values), key=lambda kv: kv[1])
    q_values = [1.0] * m
    running_min = 1.0
    for rank_idx in range(m - 1, -1, -1):
        orig_idx, pval = indexed[rank_idx]
        rank = rank_idx + 1
        q = min(1.0, (pval * m) / rank)
        running_min = min(running_min, q)
        q_values[orig_idx] = running_min
    return q_values


def _build_patterns(feat_df: pd.DataFrame, fdr_q: float = 0.10) -> list[dict[str, Any]]:
    """Extract top personal patterns surviving Benjamini-Hochberg FDR correction."""
    tested: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()
    for target in ("target_next_day_hrv", "target_weight_delta_7d", "target_next_day_sleep"):
        excluded = SELF_PERSISTENCE_EXCLUSIONS.get(target, set())
        corrs = top_correlations(feat_df, target, min_n=20, top_k=None)
        for c in corrs:
            sig = c["signal"]
            if sig in excluded:
                continue
            key = (sig, target)
            if key in seen:
                continue
            seen.add(key)
            tested.append({
                "signal": sig,
                "target": target,
                "r": c["spearman_r"],
                "p_value": c["p_value"],
                "n": c["n"],
            })

    if not tested:
        return []

    q_vals = _benjamini_hochberg([t["p_value"] for t in tested])
    patterns: list[dict[str, Any]] = []
    for item, q_val in zip(tested, q_vals):
        if q_val >= fdr_q or item["p_value"] >= 0.05:
            continue
        sig = item["signal"]
        target = item["target"]
        r = item["r"]
        effect = "lower" if r < 0 else "higher"
        if target == "target_weight_delta_7d":
            effect = "faster 7-day weight loss" if r < 0 else "higher 7-day weight"
            summary = f"Higher {SIGNAL_LABELS.get(sig, sig).lower()} → {effect}"
        else:
            summary = f"Higher {SIGNAL_LABELS.get(sig, sig).lower()} → {effect} {TARGET_LABELS[target]}"
        patterns.append({
            "signal": sig,
            "target": target,
            "summary": summary,
            "r": r,
            "p_value": round(float(item["p_value"]), 4),
            "q_value": round(float(q_val), 4),
            "n": item["n"],
        })

    patterns.sort(key=lambda x: (x["q_value"], -abs(x["r"])))
    return patterns[:4]


def generate_prediction(raw_df: pd.DataFrame, days: int | None = None) -> dict[str, Any]:
    """Train via CV on historical rows and score the latest day with the CV-selected models."""
    feat_df = slice_recent_days(build_features(raw_df), days)
    if feat_df.empty:
        raise ValueError("No rows in dataset")

    cv_report = run_training(raw_df, out_dir=None, days=days)
    fitted_models = cv_report.pop("_fitted_models", {})
    latest = feat_df.iloc[-1]
    latest_row_df = feat_df.iloc[[-1]]
    latest_day = str(latest["day"].date())

    # 1. Tomorrow sleep crash probability (< 5.5 h) using CV-selected model
    sleep_prob: float | None = None
    sleep_level: str | None = None
    sleep_entry = fitted_models.get("sleep_crash_next_day")
    if sleep_entry and sleep_entry.get("beats_baseline"):
        clf = sleep_entry["model"]
        sleep_feats = sleep_entry["features"]
        proba = clf.predict_proba(latest_row_df[sleep_feats])
        if proba.shape[1] >= 2:
            raw_prob = _finite(proba[0, 1])
            if raw_prob is not None:
                sleep_prob = round(raw_prob, 3)
                if sleep_prob < 0.30:
                    sleep_level = "low"
                elif sleep_prob < 0.55:
                    sleep_level = "moderate"
                else:
                    sleep_level = "high"

    # 2. Next-day HRV forecast using CV-selected model
    pred_hrv: float | None = None
    hrv_base = _finite(latest.get("hrv_28d_mean"))
    hrv_entry = fitted_models.get("next_day_hrv")
    if hrv_entry and hrv_entry.get("beats_baseline"):
        reg = hrv_entry["model"]
        hrv_feats = hrv_entry["features"]
        raw_hrv = _finite(reg.predict(latest_row_df[hrv_feats])[0])
        if raw_hrv is not None:
            pred_hrv = round(raw_hrv, 1)

    # 3. 7-day weight delta forecast using CV-selected model
    pred_wt_delta: float | None = None
    wt_entry = fitted_models.get("weight_delta_7d")
    if wt_entry and wt_entry.get("beats_baseline"):
        wreg = wt_entry["model"]
        wt_feats = wt_entry["features"]
        raw_wt = _finite(wreg.predict(latest_row_df[wt_feats])[0])
        if raw_wt is not None:
            pred_wt_delta = round(raw_wt, 2)

    compact_metrics: dict[str, Any] = {}
    for k, v in cv_report.items():
        if not isinstance(v, dict) or v.get("skipped"):
            continue
        beats = bool(v.get("beats_baseline", False))
        entry: dict[str, Any] = {
            "rows": v.get("rows"),
            "best_model": v.get("best_model"),
            "beats_baseline": beats,
            "cv": v.get("metrics_cv", {}).get(v.get("best_model", "")),
        }
        if not beats:
            entry["note"] = "did_not_beat_baseline"
        compact_metrics[k] = entry

    return _sanitize_json({
        "day": latest_day,
        "sleep_crash_prob": sleep_prob,
        "sleep_crash_level": sleep_level,
        "predicted_hrv_ms": pred_hrv,
        "hrv_baseline_28d": round(hrv_base, 1) if hrv_base is not None else None,
        "predicted_weight_delta_7d": pred_wt_delta,
        "drivers": _build_drivers(feat_df, cv_report),
        "patterns": _build_patterns(feat_df),
        "model_metrics": compact_metrics,
    })


def _sql_val(v: Any) -> str:
    if v is None:
        return "NULL"
    if isinstance(v, (bool, np.bool_)):
        return "TRUE" if bool(v) else "FALSE"
    if isinstance(v, (int, np.integer)):
        return str(int(v))
    if isinstance(v, (float, np.floating)):
        fv = float(v)
        if not math.isfinite(fv):
            return "NULL"
        return str(fv)
    if isinstance(v, (dict, list, tuple)):
        clean = _sanitize_json(v)
        return "'" + json.dumps(clean, allow_nan=False).replace("'", "''") + "'::jsonb"
    return "'" + str(v).replace("'", "''") + "'"


def build_upsert_sql(pred: dict[str, Any], user_id: str | None = None) -> str:
    cols = [
        "user_id",
        "day",
        "sleep_crash_prob",
        "sleep_crash_level",
        "predicted_hrv_ms",
        "hrv_baseline_28d",
        "predicted_weight_delta_7d",
        "drivers",
        "patterns",
        "model_metrics",
    ]
    user_literal = f"{_sql_val(user_id)}::uuid" if user_id else "NULL::uuid"
    user_expr = f"COALESCE({user_literal}, (SELECT user_id FROM log.owner WHERE singleton LIMIT 1))"
    vals = ", ".join(
        user_expr if c == "user_id" else _sql_val(pred.get(c))
        for c in cols
    )
    updates = ",\n  ".join(f"{c} = EXCLUDED.{c}" for c in cols if c not in ("user_id", "day"))
    return (
        f"INSERT INTO log.ml_predictions ({', '.join(cols)})\n"
        f"VALUES ({vals})\n"
        f"ON CONFLICT (user_id, day) DO UPDATE SET\n  {updates},\n  generated_at = now();\n"
    )


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate live ML forecast & verified patterns.")
    ap.add_argument("--input", type=str, default=None, help="CSV or JSON export of log.ml_daily_features")
    ap.add_argument("--days", type=int, default=365, help="Lookback calendar days after feature warmup (default: 365)")
    ap.add_argument("--user-id", type=str, default=os.environ.get("HEALTH_LOG_USER_ID"), help="Target user_id UUID (defaults to log.owner)")
    ap.add_argument("--sql", action="store_true", help="Emit Postgres UPSERT SQL")
    args = ap.parse_args()

    raw_df = load_from_file(args.input) if args.input else load_from_postgres()
    pred = generate_prediction(raw_df, days=args.days)
    if args.sql:
        print(build_upsert_sql(pred, user_id=args.user_id))
    else:
        print(json.dumps(pred, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
