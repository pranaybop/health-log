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
from typing import Any

import numpy as np
import pandas as pd
from sklearn.ensemble import HistGradientBoostingClassifier, HistGradientBoostingRegressor
from sklearn.impute import SimpleImputer
from sklearn.pipeline import Pipeline

from ml.data_loader import load_from_file, load_from_postgres
from ml.explore import top_correlations
from ml.features import build_features
from ml.train import (
    HRV_FEATURES,
    SLEEP_CRASH_FEATURES,
    WEIGHT_DELTA_FEATURES,
    _usable_features,
    run_training,
)

SIGNAL_LABELS: dict[str, str] = {
    "late_meeting_minutes": "Late meetings (after 5 PM)",
    "meeting_minutes": "Daily meeting load",
    "resting_hr": "Resting heart rate",
    "rhr_delta_vs_28d": "Resting HR above 28d baseline",
    "hrv_ms": "HRV",
    "hrv_delta_vs_28d": "HRV above 28d baseline",
    "temp_mean_f": "DFW heat",
    "humidity_mean_pct": "Humidity",
    "pressure_delta_24h_hpa": "24h barometric pressure shift",
    "training_load_ewm7": "7-day training load",
    "training_load_ratio": "Training load spike (ACWR)",
    "sleep_hours": "Sleep duration",
    "sleep_debt_7d": "7-day sleep debt",
    "steps": "Daily steps",
    "active_kcal": "Active calories burned",
    "est_serum_mg": "GLP-1 estimated serum level",
    "days_since_last_dose": "Days since GLP-1 dose",
    "eating_window_hours": "Eating window",
    "late_calories": "Late-night calories (after 9 PM)",
}

TARGET_LABELS: dict[str, str] = {
    "target_next_day_hrv": "next-day HRV",
    "target_next_day_sleep": "next-day sleep",
    "target_weight_delta_7d": "7-day weight change",
}


def _finite(val: Any) -> float | None:
    if val is None or pd.isna(val):
        return None
    f = float(val)
    return f if np.isfinite(f) else None


def _build_drivers(latest: pd.Series) -> list[dict[str, str]]:
    """Build up to 4 plain-English drivers explaining today's state & tomorrow's forecast."""
    drivers: list[dict[str, str]] = []

    late_m = _finite(latest.get("late_meeting_minutes"))
    if late_m and late_m > 0:
        drivers.append({
            "label": "Late meetings today",
            "direction": "caution",
            "detail": f"{int(round(late_m))} min after 5 PM — your strongest signal for lower next-day HRV.",
        })

    hrv = _finite(latest.get("hrv_ms"))
    hrv_base = _finite(latest.get("hrv_28d_mean"))
    if hrv is not None and hrv_base is not None:
        diff = hrv - hrv_base
        if abs(diff) >= 5:
            drivers.append({
                "label": "HRV vs. 28-day baseline",
                "direction": "positive" if diff > 0 else "caution",
                "detail": f"{int(round(hrv))} ms today ({'+' if diff > 0 else ''}{int(round(diff))} ms vs. {int(round(hrv_base))} ms baseline).",
            })

    debt = _finite(latest.get("sleep_debt_7d"))
    if debt is not None and debt >= 7.0:
        drivers.append({
            "label": "Accumulated sleep debt",
            "direction": "caution",
            "detail": f"{debt:.1f} h below 8 h target over the last 7 nights.",
        })

    kcal = _finite(latest.get("active_kcal"))
    kcal_7d = _finite(latest.get("active_kcal_7d_mean"))
    if kcal is not None and kcal_7d is not None and kcal_7d > 0 and kcal >= kcal_7d * 1.25:
        drivers.append({
            "label": "High active burn today",
            "direction": "caution",
            "detail": f"{int(round(kcal))} kcal active (vs. {int(round(kcal_7d))} kcal 7d avg) — watch sleep recovery.",
        })

    days_dose = _finite(latest.get("days_since_last_dose"))
    serum = _finite(latest.get("est_serum_mg"))
    if days_dose is not None and serum is not None:
        if days_dose >= 4:
            drivers.append({
                "label": f"GLP-1 Day {int(days_dose)} rebound window",
                "direction": "caution",
                "detail": f"Est. serum {serum:.2f} mg — appetite and food noise tend to rise Days 4–6.",
            })
        else:
            drivers.append({
                "label": f"GLP-1 Day {int(days_dose)} peak window",
                "direction": "positive",
                "detail": f"Est. serum {serum:.2f} mg — prioritize lean protein while appetite is low.",
            })

    temp = _finite(latest.get("temp_mean_f"))
    if temp is not None and temp >= 88.0:
        drivers.append({
            "label": "DFW heat load",
            "direction": "caution",
            "detail": f"{temp:.0f}°F mean temp — hot days correlate with lower next-day HRV.",
        })

    return drivers[:4]


def _build_patterns(feat_df: pd.DataFrame) -> list[dict[str, Any]]:
    """Extract top statistically significant personal patterns (p < 0.05)."""
    patterns: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()
    for target in ("target_next_day_hrv", "target_weight_delta_7d", "target_next_day_sleep"):
        corrs = top_correlations(feat_df, target, min_n=20, top_k=5)
        for c in corrs:
            sig = c["signal"]
            # Skip trivial self-persistence (today's HRV correlates with tomorrow's HRV)
            if target == "target_next_day_hrv" and sig in ("hrv_ms", "hrv_delta_vs_28d"):
                continue
            if c["p_value"] >= 0.05:
                continue
            key = (sig, target)
            if key in seen:
                continue
            seen.add(key)
            r = c["spearman_r"]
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
                "p_value": c["p_value"],
                "n": c["n"],
            })
    patterns.sort(key=lambda x: abs(x["r"]), reverse=True)
    return patterns[:4]


def generate_prediction(raw_df: pd.DataFrame) -> dict[str, Any]:
    """Train on historical rows and score the latest day for tomorrow's forecast."""
    feat_df = build_features(raw_df)
    if feat_df.empty:
        raise ValueError("No rows in dataset")

    cv_report = run_training(raw_df, out_dir=None)
    latest = feat_df.iloc[-1]
    latest_day = str(latest["day"].date())

    # 1. Tomorrow sleep crash probability (< 5.5 h)
    sleep_prob: float | None = None
    sleep_level: str | None = None
    sub_sleep = feat_df.dropna(subset=["target_sleep_crash_next_day"])
    sleep_feats = _usable_features(sub_sleep, SLEEP_CRASH_FEATURES)
    if len(sub_sleep) >= 40 and sleep_feats and sub_sleep["target_sleep_crash_next_day"].nunique() >= 2:
        clf = Pipeline([
            ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
            ("model", HistGradientBoostingClassifier(
                max_iter=150, max_depth=3, learning_rate=0.05,
                min_samples_leaf=15, l2_regularization=1.0, random_state=42,
            )),
        ])
        clf.fit(sub_sleep[sleep_feats], sub_sleep["target_sleep_crash_next_day"].astype(int))
        sleep_prob = round(float(clf.predict_proba(feat_df.iloc[[-1]][sleep_feats])[0, 1]), 3)
        if sleep_prob < 0.30:
            sleep_level = "low"
        elif sleep_prob < 0.55:
            sleep_level = "moderate"
        else:
            sleep_level = "high"

    # 2. Next-day HRV forecast
    pred_hrv: float | None = None
    hrv_base = _finite(latest.get("hrv_28d_mean"))
    sub_hrv = feat_df.dropna(subset=["target_next_day_hrv"])
    hrv_feats = _usable_features(sub_hrv, HRV_FEATURES)
    if len(sub_hrv) >= 40 and hrv_feats:
        reg = Pipeline([
            ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
            ("model", HistGradientBoostingRegressor(
                max_iter=150, max_depth=3, learning_rate=0.05,
                min_samples_leaf=15, l2_regularization=1.0, random_state=42,
            )),
        ])
        reg.fit(sub_hrv[hrv_feats], sub_hrv["target_next_day_hrv"].astype(float))
        pred_hrv = round(float(reg.predict(feat_df.iloc[[-1]][hrv_feats])[0]), 1)

    # 3. 7-day weight delta forecast (when enough exact 7-day weigh-in pairs exist)
    pred_wt_delta: float | None = None
    sub_wt = feat_df.dropna(subset=["target_weight_delta_7d"])
    wt_feats = _usable_features(sub_wt, WEIGHT_DELTA_FEATURES)
    if len(sub_wt) >= 40 and wt_feats:
        wreg = Pipeline([
            ("imputer", SimpleImputer(strategy="median", keep_empty_features=True)),
            ("model", HistGradientBoostingRegressor(
                max_iter=150, max_depth=3, learning_rate=0.05,
                min_samples_leaf=10, l2_regularization=1.0, random_state=42,
            )),
        ])
        wreg.fit(sub_wt[wt_feats], sub_wt["target_weight_delta_7d"].astype(float))
        pred_wt_delta = round(float(wreg.predict(feat_df.iloc[[-1]][wt_feats])[0]), 2)

    compact_metrics = {
        k: {
            "rows": v.get("rows"),
            "best_model": v.get("best_model"),
            "cv": v.get("metrics_cv", {}).get(v.get("best_model", "")),
        }
        for k, v in cv_report.items()
        if not v.get("skipped")
    }

    return {
        "day": latest_day,
        "sleep_crash_prob": sleep_prob,
        "sleep_crash_level": sleep_level,
        "predicted_hrv_ms": pred_hrv,
        "hrv_baseline_28d": round(hrv_base, 1) if hrv_base is not None else None,
        "predicted_weight_delta_7d": pred_wt_delta,
        "drivers": _build_drivers(latest),
        "patterns": _build_patterns(feat_df),
        "model_metrics": compact_metrics,
    }


def _sql_val(v: Any) -> str:
    if v is None:
        return "NULL"
    if isinstance(v, (int, float)):
        return str(v)
    if isinstance(v, (dict, list)):
        return "'" + json.dumps(v).replace("'", "''") + "'::jsonb"
    return "'" + str(v).replace("'", "''") + "'"


def build_upsert_sql(pred: dict[str, Any]) -> str:
    cols = [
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
    vals = ", ".join(_sql_val(pred.get(c)) for c in cols)
    updates = ",\n  ".join(f"{c} = EXCLUDED.{c}" for c in cols if c != "day")
    return (
        f"INSERT INTO log.ml_predictions ({', '.join(cols)})\n"
        f"VALUES ({vals})\n"
        f"ON CONFLICT (day) DO UPDATE SET\n  {updates},\n  generated_at = now();\n"
    )


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate live ML forecast & verified patterns.")
    ap.add_argument("--input", type=str, default=None, help="CSV or JSON export of log.ml_daily_features")
    ap.add_argument("--days", type=int, default=365, help="Lookback days (default: 365)")
    ap.add_argument("--sql", action="store_true", help="Emit Postgres UPSERT SQL")
    args = ap.parse_args()

    raw_df = load_from_file(args.input) if args.input else load_from_postgres()
    if args.days:
        raw_df = raw_df.tail(args.days).reset_index(drop=True)

    pred = generate_prediction(raw_df)
    if args.sql:
        print(build_upsert_sql(pred))
    else:
        print(json.dumps(pred, indent=2))


if __name__ == "__main__":
    main()
