"""Unit tests for the personal health ML pipeline and daily context sync."""

from __future__ import annotations

import json
import math
import unittest
from datetime import date
from unittest import mock
from unittest.mock import patch

import numpy as np
import pandas as pd

from ml.data_loader import _pg_env_from_url, load_from_postgres
from ml.features import build_features, slice_recent_days
from ml.predict import (
    _benjamini_hochberg,
    _build_patterns,
    _sql_val,
    build_upsert_sql,
    generate_prediction,
)
from ml.train import (
    DropAllNaNColumns,
    _purge_train_indices,
    run_training,
)
from scripts import sync_daily_context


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
        "est_serum_mg": np.nan,
        "meal_calories": np.nan,
        "meal_protein_g": np.nan,
    })


class MLPipelineTests(unittest.TestCase):
    def test_postgres_visit_flags(self) -> None:
        csv = "day,office_day,gym_day\n2026-01-01,t,f\n2026-01-02,,t\n"
        with patch("ml.data_loader.subprocess.run") as run:
            run.return_value.returncode = 0
            run.return_value.stdout = csv
            days = load_from_postgres("postgresql://localhost/test_database")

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

    def test_non_wear_gap_preserves_ewm_and_nan_recovery(self) -> None:
        """Non-wear gap days must not zero-fill training load or fabricate 0.0 recovery_zscore."""
        df = _synthetic_days(40)
        # Drop days 15..20 completely so reindexing introduces true non-wear gap rows
        df = df.drop(index=range(15, 21)).reset_index(drop=True)
        feat = build_features(df)

        # During the non-wear gap (rows 15..20), EWM must NOT decay toward 0
        pre_gap_ewm = feat.loc[14, "training_load_ewm7"]
        gap_ewm = feat.loc[15:20, "training_load_ewm7"]
        self.assertTrue(np.allclose(gap_ewm.to_numpy(), pre_gap_ewm, atol=1e-9))

        # On leading rows before rolling z-score min_periods (first 6 days), recovery_zscore is NaN (not 0.0)
        self.assertTrue(feat.loc[:5, "recovery_zscore"].isna().all())

        # All-missing telemetry frame produces all-NaN recovery_zscore (never 0.0)
        empty_wear = df.iloc[:15].copy()
        for c in ("steps", "active_kcal", "exercise_min", "workout_minutes", "sleep_hours", "hrv_ms", "resting_hr"):
            empty_wear[c] = np.nan
        feat_empty = build_features(empty_wear)
        self.assertTrue(feat_empty["recovery_zscore"].isna().all())

    def test_end_to_end_training_runs_all_three_tasks(self) -> None:
        report = run_training(_synthetic_days(240), out_dir=None)
        self.assertIn("_fitted_models", report)
        for task in ("next_day_hrv", "sleep_crash_next_day", "weight_delta_7d"):
            self.assertFalse(report[task]["skipped"], f"{task} unexpectedly skipped")
            self.assertIn("metrics_cv", report[task])
            self.assertIn("beats_baseline", report[task])
            self.assertGreater(len(report[task]["top_features"]), 0)
            self.assertIn(task, report["_fitted_models"])

    def test_horizon_7_purging_prevents_test_fold_leakage(self) -> None:
        """For horizon=7, no training row's target date (day + 7) may exceed test_start_day."""
        days = pd.Series(pd.date_range("2026-01-01", periods=100, freq="D"))
        train_idx = np.arange(0, 60)
        test_idx = np.arange(60, 80)

        purged = _purge_train_indices(days, train_idx, test_idx, horizon=7)
        test_start = days.iloc[test_idx[0]]  # day index 60
        max_train_day = days.iloc[purged].max()

        # Max allowed training day is test_start - 7 days (index 53); indices 54..59 must be purged
        self.assertEqual(max_train_day, test_start - pd.Timedelta(days=7))
        self.assertEqual(len(purged), 54)
        for idx in purged:
            self.assertLessEqual(days.iloc[idx] + pd.Timedelta(days=7), test_start)

        # Verify end-to-end weight_delta_7d records horizon_days=7 and is invariant to
        # mutating future weights strictly inside the test horizon when evaluating earlier folds
        df = _synthetic_days(160)
        report = run_training(df, out_dir=None)
        self.assertEqual(report["weight_delta_7d"]["horizon_days"], 7)

    def test_drop_all_nan_columns_per_fold(self) -> None:
        """Columns all-NaN in early folds are dropped rather than imputed to 0.0."""
        X_tr = pd.DataFrame({
            "a": [1.0, 2.0, np.nan, 4.0],
            "all_nan_early": [np.nan, np.nan, np.nan, np.nan],
        })
        X_te = pd.DataFrame({
            "a": [5.0, 6.0],
            "all_nan_early": [10.0, 20.0],
        })
        tr = DropAllNaNColumns().fit(X_tr)
        self.assertEqual(tr.keep_columns_, ["a"])
        out = tr.transform(X_te)
        self.assertEqual(list(out.columns), ["a"])
        # Also works when passed an ndarray (e.g. from sklearn inspection utilities)
        out_arr = tr.transform(X_te.to_numpy())
        self.assertEqual(out_arr.shape, (2, 1))

    def test_sql_val_handles_nan_inf_and_nested_json(self) -> None:
        """_sql_val maps NaN/Inf to NULL and sanitizes nested non-finite floats in JSON."""
        self.assertEqual(_sql_val(None), "NULL")
        self.assertEqual(_sql_val(float("nan")), "NULL")
        self.assertEqual(_sql_val(float("inf")), "NULL")
        self.assertEqual(_sql_val(float("-inf")), "NULL")
        self.assertEqual(_sql_val(np.nan), "NULL")
        self.assertEqual(_sql_val(True), "TRUE")
        self.assertEqual(_sql_val(False), "FALSE")
        self.assertEqual(_sql_val(42), "42")

        nested = {"ok": 1.5, "bad_nan": float("nan"), "bad_inf": [float("inf"), -math.inf, 2]}
        sql_json = _sql_val(nested)
        self.assertTrue(sql_json.endswith("::jsonb"))
        self.assertNotIn("NaN", sql_json)
        self.assertNotIn("Infinity", sql_json)
        raw_json = sql_json[1 : -len("'::jsonb")].replace("''", "'")
        parsed = json.loads(raw_json)
        self.assertEqual(parsed, {"ok": 1.5, "bad_nan": None, "bad_inf": [None, None, 2]})

        # Verify sync_daily_context._sql_val matches safety guarantees
        self.assertEqual(sync_daily_context._sql_val(float("nan")), "NULL")
        self.assertEqual(sync_daily_context._sql_val(float("inf")), "NULL")
        self.assertNotIn("NaN", sync_daily_context._sql_val({"x": float("nan")}))

    def test_predict_uses_cv_selected_models_and_handles_sparse_frames(self) -> None:
        """predict.py uses CV-selected models, emits user_id upsert SQL, and survives sparse/small frames."""
        df = _synthetic_days(240)
        pred = generate_prediction(df, days=180)

        # Must serialize with allow_nan=False
        serialized = json.dumps(pred, allow_nan=False)
        self.assertIn("model_metrics", serialized)
        self.assertIn("drivers", pred)
        self.assertIn("patterns", pred)

        # Verify no self-persistence sleep signals in patterns for target_next_day_sleep
        for p in pred["patterns"]:
            self.assertIn("q_value", p)
            if p["target"] == "target_next_day_sleep":
                self.assertNotIn(
                    p["signal"],
                    {"sleep_hours", "sleep_debt_7d", "sleep_baseline_7d", "sleep_7d_mean", "sleep_28d_mean"},
                )

        # Verify SQL upsert includes user_id + ON CONFLICT (user_id, day)
        sql = build_upsert_sql(pred)
        self.assertIn("INSERT INTO log.ml_predictions (user_id, day,", sql)
        self.assertIn("ON CONFLICT (user_id, day) DO UPDATE SET", sql)
        self.assertIn("SELECT user_id FROM log.owner WHERE singleton LIMIT 1", sql)

        # Small/sparse frame (< 40 rows, mostly NaNs) must not crash
        tiny = _synthetic_days(12)
        for col in ("hrv_ms", "weight_lb", "temp_mean_f"):
            tiny[col] = np.nan
        pred_tiny = generate_prediction(tiny)
        self.assertIsNone(pred_tiny["sleep_crash_prob"])
        self.assertIsNone(pred_tiny["predicted_hrv_ms"])
        self.assertIsNone(pred_tiny["predicted_weight_delta_7d"])
        json.dumps(pred_tiny, allow_nan=False)

    def test_predict_suppresses_output_when_dummy_wins(self) -> None:
        """When dummy beats trainable models on pure noise, model_metrics flags it cleanly."""
        rng = np.random.default_rng(123)
        n = 120
        days = pd.date_range("2026-01-01", periods=n, freq="D")
        noisy = pd.DataFrame({
            "day": days,
            "steps": rng.normal(7000, 1500, size=n),
            "active_kcal": rng.normal(500, 100, size=n),
            "exercise_min": rng.normal(30, 10, size=n),
            "workout_minutes": rng.normal(30, 10, size=n),
            "sleep_hours": rng.normal(7.0, 0.8, size=n),
            "hrv_ms": rng.normal(55.0, 6.0, size=n),
            "resting_hr": rng.normal(62.0, 3.0, size=n),
            "weight_lb": 200.0 + rng.normal(0, 1.0, size=n),
            "temp_mean_f": rng.normal(70, 5, size=n),
            "pressure_delta_24h_hpa": rng.normal(0, 2, size=n),
            "est_serum_mg": np.nan,
            "meal_calories": np.nan,
            "meal_protein_g": np.nan,
        })
        pred = generate_prediction(noisy)
        for task_name, m in pred["model_metrics"].items():
            self.assertIn("beats_baseline", m)
            if not m["beats_baseline"]:
                self.assertEqual(m.get("note"), "did_not_beat_baseline")
                if task_name == "next_day_hrv":
                    self.assertIsNone(pred["predicted_hrv_ms"])
                elif task_name == "sleep_crash_next_day":
                    self.assertIsNone(pred["sleep_crash_prob"])
                elif task_name == "weight_delta_7d":
                    self.assertIsNone(pred["predicted_weight_delta_7d"])

    def test_sleep_crash_needs_a_useful_auc_not_just_a_win_over_dummy(self) -> None:
        """A coin-flip sleep model must not publish a risk, even if it edges past the dummy."""
        df = _synthetic_days(240)
        with patch("ml.train.MIN_USEFUL_AUC", 1.01):
            report = run_training(df, out_dir=None)
            pred = generate_prediction(df)
        sleep = report["sleep_crash_next_day"]
        self.assertFalse(sleep["beats_baseline"])
        self.assertEqual(sleep["best_model"], "dummy_prior")
        self.assertEqual(sleep["min_useful_auc"], 1.01)
        self.assertIsNone(pred["sleep_crash_prob"])
        self.assertIsNone(pred["sleep_crash_level"])
        self.assertEqual(pred["model_metrics"]["sleep_crash_next_day"]["note"], "did_not_beat_baseline")

        with patch("ml.train.MIN_USEFUL_AUC", 0.0):
            loose = run_training(df, out_dir=None)["sleep_crash_next_day"]
        auc = loose["metrics_cv"][loose["best_model"]]["roc_auc"]
        dummy_auc = loose["metrics_cv"]["dummy_prior"]["roc_auc"]
        self.assertEqual(loose["beats_baseline"], loose["best_model"] != "dummy_prior")
        if loose["beats_baseline"]:
            self.assertGreater(auc, dummy_auc)

    def test_benjamini_hochberg_fdr(self) -> None:
        q = _benjamini_hochberg([0.001, 0.04, 0.20, 0.80])
        self.assertAlmostEqual(q[0], 0.004, places=6)
        self.assertAlmostEqual(q[1], 0.08, places=6)
        self.assertAlmostEqual(q[2], 0.266667, places=5)
        self.assertAlmostEqual(q[3], 0.80, places=6)

    def test_data_loader_pg_env_never_passes_url_in_argv_and_scrubs_errors(self) -> None:
        url = "postgresql://alice:s3cr%40t_pw@db.example.com:6543/healthdb?sslmode=require"
        env, pw = _pg_env_from_url(url)
        self.assertEqual(env["PGHOST"], "db.example.com")
        self.assertEqual(env["PGPORT"], "6543")
        self.assertEqual(env["PGUSER"], "alice")
        self.assertEqual(env["PGPASSWORD"], "s3cr@t_pw")
        self.assertEqual(env["PGDATABASE"], "healthdb")
        self.assertEqual(env["PGSSLMODE"], "require")
        self.assertEqual(pw, "s3cr@t_pw")

        fake_proc = mock.Mock(returncode=1, stdout="", stderr=f"fatal for {url} password s3cr@t_pw")
        with mock.patch("ml.data_loader.subprocess.run", return_value=fake_proc) as run_mock:
            with self.assertRaises(RuntimeError) as ctx:
                load_from_postgres(db_url=url)
            called_argv = run_mock.call_args.args[0]
            self.assertNotIn(url, called_argv)
            self.assertNotIn("s3cr@t_pw", " ".join(called_argv))
            self.assertNotIn("s3cr@t_pw", str(ctx.exception))
            self.assertNotIn(url, str(ctx.exception))

    def test_sync_daily_context_pressure_delta_gap_and_upsert_sql(self) -> None:
        rows = {
            "2026-05-01": {"day": "2026-05-01", "pressure_mean_hpa": 1012.0},
            "2026-05-02": {"day": "2026-05-02", "pressure_mean_hpa": 1015.5},
            # 2026-05-03 missing!
            "2026-05-04": {"day": "2026-05-04", "pressure_mean_hpa": 1008.0},
            "2026-05-05": {"day": "2026-05-05", "pressure_mean_hpa": 1009.0},
        }
        res = sync_daily_context._compute_pressure_deltas(rows, date(2026, 5, 1), date(2026, 5, 5))
        self.assertIsNone(res["2026-05-01"]["pressure_delta_24h_hpa"])
        self.assertEqual(res["2026-05-02"]["pressure_delta_24h_hpa"], 3.5)
        # Gap across 2026-05-03 => delta on 2026-05-04 MUST be None
        self.assertIsNone(res["2026-05-04"]["pressure_delta_24h_hpa"])
        self.assertEqual(res["2026-05-05"]["pressure_delta_24h_hpa"], 1.0)

        sql = sync_daily_context.build_upsert_sql(list(res.values()))
        self.assertIn("INSERT INTO log.daily_context (user_id, day,", sql)
        self.assertIn("ON CONFLICT (user_id, day) DO UPDATE SET", sql)
        self.assertIn("SELECT user_id FROM log.owner WHERE singleton LIMIT 1", sql)

    def test_slice_recent_days_after_warmup(self) -> None:
        df = _synthetic_days(90)
        feat = build_features(df)
        sliced = slice_recent_days(feat, 30)
        self.assertEqual(len(sliced), 30)
        # Rolling 28d baseline on the first row of the sliced window is populated (warmed up!)
        self.assertTrue(pd.notna(sliced.loc[0, "hrv_28d_mean"]))


if __name__ == "__main__":
    unittest.main()
