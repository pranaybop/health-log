"""Load daily health feature tables from CSV/JSON export or Supabase Postgres."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import pandas as pd

NUMERIC_COLUMNS = [
    "day_of_week",
    "steps",
    "distance_mi",
    "active_kcal",
    "exercise_min",
    "stand_hours",
    "resting_hr",
    "hrv_ms",
    "vo2max",
    "sleep_hours",
    "sleep_hr",
    "sedentary_hr",
    "hr_min",
    "hr_max",
    "weight_lb",
    "body_fat_pct",
    "lean_mass_lb",
    "basal_kcal",
    "respiratory_rate",
    "spo2_avg",
    "wrist_temp_f",
    "sleep_rem_min",
    "sleep_deep_min",
    "sleep_core_min",
    "sleep_awake_min",
    "sleep_bedtime_hour",
    "sleep_wake_hour",
    "daylight_min",
    "hr_recovery_1min_bpm",
    "walking_hr_avg",
    "running_speed_mph",
    "running_power_w",
    "dietary_caffeine_mg",
    "dietary_sodium_mg",
    "dietary_sugar_g",
    "alcohol_drinks",
    "whoop_hrv_rmssd_ms",
    "whoop_stress",
    "meal_count",
    "meal_calories",
    "meal_protein_g",
    "meal_carbs_g",
    "meal_fat_g",
    "meal_fiber_g",
    "first_meal_hour",
    "last_meal_hour",
    "eating_window_hours",
    "overnight_fast_hours",
    "late_calories",
    "protein_per_1000_kcal",
    "days_since_last_dose",
    "last_dose_mg",
    "est_serum_mg",
    "workout_count",
    "workout_minutes",
    "raw_load",
    "acute_load_7d",
    "chronic_load_28d",
    "acwr",
    "temp_max_f",
    "temp_min_f",
    "temp_mean_f",
    "humidity_mean_pct",
    "precip_in",
    "wind_max_mph",
    "pressure_mean_hpa",
    "pressure_delta_24h_hpa",
    "meeting_count",
    "meeting_minutes",
    "late_meeting_minutes",
    "first_meeting_hour",
    "last_meeting_hour",
    "food_noise",
    "energy",
    "mood",
    "sleep_quality",
    "office_minutes",
    "gym_minutes",
    "side_effect_count",
    "max_side_effect_severity",
]


def _normalize_frame(df: pd.DataFrame) -> pd.DataFrame:
    df = df.copy()
    if "day" not in df.columns and "date" in df.columns:
        df = df.rename(columns={"date": "day"})
    df["day"] = pd.to_datetime(df["day"])
    df = df.sort_values("day").drop_duplicates(subset=["day"], keep="last").reset_index(drop=True)

    for col in NUMERIC_COLUMNS:
        if col in df.columns:
            df[col] = pd.to_numeric(df[col], errors="coerce")
        else:
            df[col] = float("nan")

    for bcol in ("office_day", "gym_day"):
        if bcol in df.columns:
            flags = df[bcol].replace({"t": "1", "f": "0"})
            df[bcol] = pd.to_numeric(flags).fillna(0).astype(int)
        else:
            df[bcol] = 0

    return df


def load_from_file(path: str | Path) -> pd.DataFrame:
    """Load ml_daily_features from a JSON or CSV file."""
    p = Path(path)
    if not p.exists():
        raise FileNotFoundError(f"Input file not found: {p}")
    if p.suffix.lower() == ".json":
        with p.open("r", encoding="utf-8") as fh:
            data = json.load(fh)
        df = pd.DataFrame(data)
    else:
        df = pd.read_csv(p)
    return _normalize_frame(df)


def load_from_postgres(db_url: str | None = None) -> pd.DataFrame:
    """Query log.ml_daily_features directly via psql (using SUPABASE_DB_URL)."""
    url = db_url or os.environ.get("SUPABASE_DB_URL")
    if not url:
        raise EnvironmentError(
            "Set SUPABASE_DB_URL or pass --input <path-to-csv-or-json>."
        )
    sql = "COPY (SELECT * FROM log.ml_daily_features ORDER BY day ASC) TO STDOUT WITH CSV HEADER"
    proc = subprocess.run(
        ["psql", url, "-v", "ON_ERROR_STOP=1", "-c", sql],
        capture_output=True,
        text=True,
        check=True,
    )
    from io import StringIO

    df = pd.read_csv(StringIO(proc.stdout))
    return _normalize_frame(df)
