#!/usr/bin/env python3
"""Explore signal strength, data completeness, and Spearman correlations on health telemetry."""

from __future__ import annotations

import argparse
import json
from typing import Any

import pandas as pd
from scipy.stats import spearmanr

from ml.data_loader import load_from_file, load_from_postgres
from ml.features import build_features, slice_recent_days

CANDIDATE_SIGNALS = [
    "sleep_hours",
    "sleep_debt_7d",
    "hrv_ms",
    "hrv_delta_vs_28d",
    "resting_hr",
    "rhr_delta_vs_28d",
    "steps",
    "active_kcal",
    "training_load_ewm7",
    "training_load_ratio",
    "recovery_zscore",
    "temp_mean_f",
    "humidity_mean_pct",
    "pressure_delta_24h_hpa",
    "meeting_minutes",
    "late_meeting_minutes",
    "est_serum_mg",
    "days_since_last_dose",
    "eating_window_hours",
    "overnight_fast_hours",
    "late_calories",
    "meal_calories",
    "meal_protein_g",
]


def top_correlations(
    df: pd.DataFrame,
    target: str,
    min_n: int = 20,
    top_k: int | None = 8,
) -> list[dict[str, Any]]:
    if df.empty or target not in df.columns:
        return []
    rows = []
    for col in CANDIDATE_SIGNALS:
        if col not in df.columns or col == target:
            continue
        pair = df[[col, target]].dropna()
        if len(pair) < min_n or pair[col].nunique() < 2 or pair[target].nunique() < 2:
            continue
        rho, pval = spearmanr(pair[col], pair[target])
        if pd.notna(rho) and pd.notna(pval):
            rows.append({
                "signal": col,
                "spearman_r": round(float(rho), 3),
                "p_value": round(float(pval), 6),
                "n": int(len(pair)),
            })
    rows.sort(key=lambda r: abs(r["spearman_r"]), reverse=True)
    return rows if top_k is None else rows[:top_k]


def main() -> None:
    ap = argparse.ArgumentParser(description="Explore personal health signals & correlations.")
    ap.add_argument("--input", type=str, default=None, help="CSV or JSON export of log.ml_daily_features")
    ap.add_argument("--days", type=int, default=365, help="Lookback calendar days after feature warmup (default: 365)")
    args = ap.parse_args()

    raw_df = load_from_file(args.input) if args.input else load_from_postgres()
    feat_df = slice_recent_days(build_features(raw_df), args.days)
    if feat_df.empty:
        print(
            json.dumps(
                {
                    "days_total": 0,
                    "date_range": [],
                    "non_null_counts": {},
                    "correlations": {},
                },
                indent=2,
            )
        )
        return

    report = {
        "days_total": int(len(feat_df)),
        "date_range": [str(feat_df["day"].iloc[0].date()), str(feat_df["day"].iloc[-1].date())],
        "non_null_counts": {
            col: int(feat_df[col].notna().sum())
            for col in [
                "weight_lb",
                "sleep_hours",
                "hrv_ms",
                "resting_hr",
                "steps",
                "temp_mean_f",
                "pressure_delta_24h_hpa",
                "meeting_minutes",
                "est_serum_mg",
                "meal_calories",
            ]
            if col in feat_df.columns
        },
        "correlations": {
            "target_next_day_hrv": top_correlations(feat_df, "target_next_day_hrv"),
            "target_next_day_sleep": top_correlations(feat_df, "target_next_day_sleep"),
            "target_weight_delta_7d": top_correlations(feat_df, "target_weight_delta_7d"),
        },
    }
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
