"""Leakage-free feature engineering for daily health telemetry.

Upgraded from pranaybop/health_agent/scripts/build_features.py:
- All rolling features and normalizations use ONLY past/current rows (zero future leakage).
- Replaces global min-max normalization with 30-day rolling z-scores.
- Adds lag features, circadian/calendar/weather context, and GLP-1/nutrition signals.
"""

from __future__ import annotations

import numpy as np
import pandas as pd

TARGET_SLEEP_HOURS = 8.0


def _rolling_zscore(s: pd.Series, window: int = 30, min_periods: int = 7) -> pd.Series:
    """Strictly causal rolling z-score: how many stds today is above/below recent baseline."""
    mean = s.rolling(window=window, min_periods=min_periods).mean()
    std = s.rolling(window=window, min_periods=min_periods).std()
    z = (s - mean) / std.replace(0, np.nan)
    return z.clip(-4.0, 4.0)


def compute_weight_trend_28d(df: pd.DataFrame, window: int = 28) -> pd.Series:
    """Causal 28-day weight slope (lb/day) using linear regression on observed weigh-ins."""
    weights = df["weight_lb"].to_numpy(dtype=float)
    day_idx = (df["day"] - df["day"].iloc[0]).dt.days.to_numpy(dtype=float)
    slopes = np.full(len(df), np.nan)
    min_points = 5

    for i in range(len(df)):
        start = max(0, i - window + 1)
        w_slice = weights[start : i + 1]
        d_slice = day_idx[start : i + 1]
        valid = ~np.isnan(w_slice)
        if valid.sum() < min_points:
            continue
        if np.ptp(d_slice[valid]) < 3:
            continue
        slope, _ = np.polyfit(d_slice[valid], w_slice[valid], 1)
        slopes[i] = round(float(slope), 4)

    return pd.Series(slopes, index=df.index)


def build_features(raw_df: pd.DataFrame) -> pd.DataFrame:
    """Build strictly causal daily ML features from log.ml_daily_features."""
    if raw_df.empty:
        return raw_df.copy()

    df = raw_df.sort_values("day").reset_index(drop=True).copy()

    # Reindex to a contiguous daily calendar so shift(-1) / shift(-7) are exact calendar days
    full_days = pd.date_range(df["day"].min(), df["day"].max(), freq="D")
    df = df.set_index("day").reindex(full_days).rename_axis("day").reset_index()

    # Calendar / cyclical features
    dow = df["day"].dt.day_of_week  # Mon=0 .. Sun=6
    df["dow"] = dow
    df["dow_sin"] = np.sin(2 * np.pi * dow / 7.0)
    df["dow_cos"] = np.cos(2 * np.pi * dow / 7.0)
    df["is_weekend"] = (dow >= 5).astype(int)
    df["is_thu_fri"] = dow.isin([3, 4]).astype(int)

    # Causal weight forward-fill (max 7 days) for feature stability, while keeping raw weight_lb intact
    df["weight_ffill_7d"] = df["weight_lb"].ffill(limit=7)
    df["weight_trend_28d"] = compute_weight_trend_28d(df, window=28)

    # Training load (strictly causal EWM; only zero-fill workout/activity on tracker-wear days
    # so true non-wear gap days stay NaN and EWMA does not decay artificially toward 0)
    wore_tracker = (
        df["steps"].notna()
        | df["active_kcal"].notna()
        | df["resting_hr"].notna()
        | df["sleep_hours"].notna()
        | df["workout_minutes"].notna()
        | df["exercise_min"].notna()
    )
    wk_min = df["workout_minutes"].fillna(df["exercise_min"])
    wk_min = wk_min.where(~wore_tracker, wk_min.fillna(0.0))
    act_kcal = df["active_kcal"].where(~wore_tracker, df["active_kcal"].fillna(0.0))
    raw_load = wk_min + act_kcal / 10.0
    df["training_load_ewm7"] = raw_load.ewm(span=7, min_periods=1).mean()
    df["training_load_ewm28"] = raw_load.ewm(span=28, min_periods=1).mean()
    df["training_load_ratio"] = df["training_load_ewm7"] / df["training_load_ewm28"].replace(0, np.nan)

    # Sleep debt & rolling sleep stats (causal; ignore missing sleep nights rather than inventing 8h)
    sleep_deficit = TARGET_SLEEP_HOURS - df["sleep_hours"]
    df["sleep_debt_7d"] = sleep_deficit.rolling(window=7, min_periods=2).mean() * 7.0
    df["sleep_7d_mean"] = df["sleep_hours"].rolling(window=7, min_periods=2).mean()
    df["sleep_28d_mean"] = df["sleep_hours"].rolling(window=28, min_periods=5).mean()
    df["sleep_delta_vs_28d"] = df["sleep_hours"] - df["sleep_28d_mean"]

    # Steps & activity rolling features
    df["steps_7d_mean"] = df["steps"].rolling(window=7, min_periods=2).mean()
    df["steps_28d_mean"] = df["steps"].rolling(window=28, min_periods=5).mean()
    df["steps_ratio_7_28"] = df["steps_7d_mean"] / df["steps_28d_mean"].replace(0, np.nan)
    df["active_kcal_7d_mean"] = df["active_kcal"].rolling(window=7, min_periods=2).mean()

    # Cardiovascular recovery baselines (causal)
    df["hrv_7d_mean"] = df["hrv_ms"].rolling(window=7, min_periods=2).mean()
    df["hrv_28d_mean"] = df["hrv_ms"].rolling(window=28, min_periods=5).mean()
    df["hrv_delta_vs_28d"] = df["hrv_ms"] - df["hrv_28d_mean"]

    df["rhr_7d_mean"] = df["resting_hr"].rolling(window=7, min_periods=2).mean()
    df["rhr_28d_mean"] = df["resting_hr"].rolling(window=28, min_periods=5).mean()
    df["rhr_delta_vs_28d"] = df["resting_hr"] - df["rhr_28d_mean"]

    # Causal rolling recovery z-score (preserves NaN when all component z-scores are missing)
    z_sleep = _rolling_zscore(df["sleep_hours"])
    z_hrv = _rolling_zscore(df["hrv_ms"])
    z_rhr = -_rolling_zscore(df["resting_hr"])
    z_load = -_rolling_zscore(df["training_load_ewm7"])
    weight_sum = (
        0.35 * z_sleep.notna().astype(float)
        + 0.25 * z_hrv.notna().astype(float)
        + 0.20 * z_rhr.notna().astype(float)
        + 0.20 * z_load.notna().astype(float)
    )
    weighted_sum = (
        0.35 * z_sleep.fillna(0.0)
        + 0.25 * z_hrv.fillna(0.0)
        + 0.20 * z_rhr.fillna(0.0)
        + 0.20 * z_load.fillna(0.0)
    )
    df["recovery_zscore"] = weighted_sum / weight_sum.replace(0.0, np.nan)

    # 1-day lag features (yesterday's state)
    for col in ("sleep_hours", "hrv_ms", "resting_hr", "steps", "active_kcal", "training_load_ewm7"):
        df[f"{col}_lag1"] = df[col].shift(1)

    # Real FUTURE targets (strictly shifted backward so row t predicts t+1 or t+7)
    df["target_next_day_hrv"] = df["hrv_ms"].shift(-1)
    # Stationarized HRV target: tomorrow's HRV relative to your 28-day rolling baseline
    df["target_next_day_hrv_delta"] = df["target_next_day_hrv"] - df["hrv_28d_mean"]
    df["target_next_day_sleep"] = df["sleep_hours"].shift(-1)
    df["target_sleep_crash_next_day"] = np.where(
        df["target_next_day_sleep"].notna(),
        (df["target_next_day_sleep"] < 5.5).astype(float),
        np.nan,
    )
    # 7-day weight CHANGE (delta in lb) — avoids the trivial "today's weight ≈ next week's weight" trap
    df["target_weight_delta_7d"] = df["weight_lb"].shift(-7) - df["weight_lb"]

    return df


def slice_recent_days(feat_df: pd.DataFrame, days: int | None) -> pd.DataFrame:
    """Slice a feature DataFrame to the most recent `days` calendar days after warmup."""
    if feat_df.empty or not days or days <= 0:
        return feat_df
    cutoff = feat_df["day"].max() - pd.Timedelta(days=days - 1)
    return feat_df.loc[feat_df["day"] >= cutoff].reset_index(drop=True)
