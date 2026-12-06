"""Unit tests for the personal health ML pipeline (verifying zero future leakage)."""

from __future__ import annotations

import unittest
from unittest.mock import patch

import numpy as np
import pandas as pd

from ml.data_loader import load_from_postgres
from ml.features import build_features
from ml.train import run_training


def _synthetic_days(n: int = 240) -> pd.DataFrame:
    rng = np.random.default_rng(7)
    days = pd.date_range("2026-01-01", periods=n, freq="D")
    dow = days.day_of_week
    sleep = 7.2 - 1.8 * (dow == 3) + rng.normal(0, 0.7, size=n)
    hrv = 52.0 + 3.0 * (sleep - 7.0) + rng.normal(0, 5.0, size=n)
    rhr = 64.0 - 0.15 * (hrv - 52.0) + rng.normal(0, 2.0, size=n)
    steps = 7500 + rng.normal(0, 2000, size=n)
    active_kcal = 600 + 0.04 * steps + rng.normal(0, 80, size=n)
    weight = 270.0 - 0.06 * np.arange(n) + rng.normal(0, 0.6, size=n)

    return pd.DataFrame({
        "day": days,
        "steps": np.clip(steps, 1000, 25000),
        "active_kcal": np.clip(active_kcal, 150, 2000),
        "exercise_min": np.clip(rng.normal(35, 15, size=n), 0, 120),
        "workout_minutes": np.clip(rng.normal(35, 15, size=n), 0, 120),
        "sleep_hours": np.clip(sleep, 2.5, 10.0),
        "hrv_ms": np.clip(hrv, 20, 110),
        "resting_hr": np.clip(rhr, 48, 85),
        "weight_lb": weight,
        "temp_mean_f": 70 + 15 * np.sin(np.arange(n) / 30.0),
        "pressure_delta_24h_hpa": rng.normal(0, 3.5, size=n),
        "meeting_minutes": rng.choice([0, 30, 60, 120], size=n),
        "late_meeting_minutes": rng.choice([0, 0, 0, 60], size=n),
        "est_serum_mg": np.nan,
        "meal_calories": np.nan,
        "meal_protein_g": np.nan,
    })


class MLPipelineTests(unittest.TestCase):
    def test_postgres_visit_flags(self) -> None:
        csv = "day,office_day,gym_day\n2026-01-01,t,f\n2026-01-02,,t\n"
        with patch("ml.data_loader.subprocess.run") as run:
            run.return_value.stdout = csv
            days = load_from_postgres("test_database")

        self.assertEqual(days["office_day"].tolist(), [1, 0])
        self.assertEqual(days["gym_day"].tolist(), [0, 1])

    def test_no_future_leakage_in_features(self) -> None:
        """Mutating the last 30 days MUST NOT change any feature value on earlier days."""
        df_a = _synthetic_days(180)
        df_b = df_a.copy()
        df_b.loc[150:, ["sleep_hours", "hrv_ms", "resting_hr", "steps", "weight_lb"]] *= 2.5

        feat_a = build_features(df_a)
        feat_b = build_features(df_b)

        feature_cols = [
            "sleep_debt_7d",
            "sleep_7d_mean",
            "hrv_7d_mean",
            "hrv_28d_mean",
            "hrv_delta_vs_28d",
            "rhr_delta_vs_28d",
            "training_load_ewm7",
            "training_load_ratio",
            "weight_trend_28d",
            "recovery_zscore",
        ]
        pd.testing.assert_frame_equal(
            feat_a.loc[:149, feature_cols],
            feat_b.loc[:149, feature_cols],
            check_exact=False,
            atol=1e-9,
        )

    def test_end_to_end_training_runs_all_three_tasks(self) -> None:
        report = run_training(_synthetic_days(240), out_dir=None)
        for task in ("next_day_hrv", "sleep_crash_next_day", "weight_delta_7d"):
            self.assertFalse(report[task]["skipped"], f"{task} unexpectedly skipped")
            self.assertIn("metrics_cv", report[task])
            self.assertGreater(len(report[task]["top_features"]), 0)


if __name__ == "__main__":
    unittest.main()
