# Personal Health ML Learning Guide (`health-log/ml`)

This module folds the ML ideas from `pranaybop/health_agent` into `health-log`, powered directly by Supabase (`log.ml_daily_features`), and fixes three classic real-world ML mistakes so you can learn ML fundamentals on your own data.

---

## 1. The 3 ML Pitfalls We Fixed from `health_agent`

1. **Time-Series Data Leakage (Random Shuffle)**
   - *Old code:* `train_test_split(..., test_size=0.2)` shuffled days randomly. Because rolling features (`weight_trend_28d`, `sleep_debt`) overlap across adjacent days, the model peeked at tomorrow during training.
   - *Fix:* `TimeSeriesSplit` — every fold trains strictly on past dates and tests strictly on future dates.
2. **Target Leakage (Circular Formula)**
   - *Old code:* `train_fatigue_model` predicted `1 - recovery_score` using the same day's `[hrv, sleep_hours, training_load, resting_hr]`, which were the exact inputs to `recovery_score`. That gives fake `R² ≈ 0.99` without predicting anything.
   - *Fix:* Predict real **future** outcomes (`shift(-1)` or `shift(-7)`): next-day HRV, tomorrow's sleep crash (`< 5.5 h`), and 7-day weight *change* (`weight(t+7) - weight(t)`).
3. **Global Scaling Leakage**
   - *Old code:* `_normalize()` scaled each column using the min/max of the entire dataset (including future dates).
   - *Fix:* Causal 30-day rolling z-scores in `ml/features.py` (verified by `test_no_future_leakage_in_features` in `ml/test_pipeline.py`) and `SimpleImputer` + `StandardScaler` fit *inside* each CV fold via scikit-learn `Pipeline`.

---

## 2. How to Read Your First Real Results (365-Day Run: Dec 2025 – Dec 2026)

### Strongest raw correlations (`python3 -m ml.explore`)
- **Late meetings (`late_meeting_minutes`) → Next-day HRV:** `r = -0.343 (p = 0.0055, n = 64)` — your single strongest signal for lower next-day recovery.
- **DFW heat (`temp_mean_f`) → Next-day HRV:** `r = -0.217 (p = 0.0001, n = 336)` — hotter days measurably suppress next-day HRV.
- **7-day training load (`training_load_ewm7`) → 7-day weight change:** `r = -0.457 (p = 0.0112, n = 30)` — higher rolling training load strongly tracks 7-day weight loss.

### Model comparison (`python3 -m ml.train`)

| Task | Model Tier | Metric | What it teaches you |
|---|---|---|---|
| **Next-day HRV** (Regression, `n = 336`) | Dumb Baseline (`dummy_mean`) | **MAE 14.70 ms** | **Always beat a dumb baseline first.** Single-night Apple Watch HRV is noisy (`±15 ms`) and shifted upward over the year, so 22 raw features overfit (`ridge` 15.64, `hist_gbr` 15.25). |
| **Sleep crash `< 5.5 h`** (Classification, `n = 234`, 34% rate) | Dumb Baseline (`dummy_prior`) → `logistic_linear` → **`hist_gbc`** | **ROC-AUC 0.500 → 0.454 → 0.567** | **Non-linear tree models win here.** `hist_gbc` beats both the baseline and linear model. Top real out-of-sample predictors: `active_kcal`, `hrv_ms`, `hrv_delta_vs_28d`, `sleep_28d_mean`, `resting_hr`, `temp_mean_f`. |
| **7-day weight change** (Regression) | Skipped (`n = 30` exact 7-day pairs, threshold 40) | — | **Sample size matters.** Forward-filling missing weigh-ins fakes extra rows; weighing in daily for 2–3 more weeks unlocks honest 7-day weight-delta modeling. |

---

## 3. Core ML Concepts You Just Saw in Action

- **Regression vs. Classification:** Predicting a continuous number (`next_day_hrv`, `weight_delta_7d`) uses **MAE / RMSE / R²**; predicting a yes/no event (`sleep_crash_next_day`) uses **ROC-AUC** (0.50 = coin flip, 1.00 = perfect ranking).
- **Bias–Variance Tradeoff:** With `n ≈ 200–300` noisy daily rows, too many features cause **high variance (overfitting)**—which is why `next_day_hrv` lost to the dumb mean baseline.
- **Permutation Feature Importance:** We shuffle one feature at a time on the **held-out test fold** and measure how much accuracy drops. If shuffling a feature doesn't hurt test score, it's noise—even if it looked important during training.

---

## 4. Hands-On Experiments to Try Next

1. **Fix `next_day_hrv` to beat the baseline:**
   - Try predicting `target_next_day_hrv - hrv_28d_mean` (deviation from your 28-day baseline) so long-term fitness improvement doesn't look like drift.
   - Cut `HRV_FEATURES` down to the top 5 signals (`hrv_ms`, `resting_hr`, `late_meeting_minutes`, `temp_mean_f`, `training_load_ewm7`) and watch CV MAE drop.
2. **Add new features as they accumulate:**
   - Once the expanded HealthKit sync (PR 2) logs 30+ days of `sleep_bedtime_hour`, `daylight_min`, `hr_recovery_1min_bpm`, and `dietary_caffeine_mg`, add them to `SLEEP_CRASH_FEATURES` and re-run `python3 -m ml.train`.
   - Once `log.meals` and `log.checkins` pass ~45 days, add a 4th task: **predict high food-noise / overeating days (`meal_calories > 2500`)** using `est_serum_mg`, `sleep_hours`, and `dow_sin/dow_cos`.

---

## 5. Running Locally

```bash
uv venv .venv --python 3.12
uv pip install --python .venv/bin/python -r ml/requirements.txt

# Run leakage & pipeline unit tests
.venv/bin/python -m unittest ml/test_pipeline.py -v

# Explore correlations & train models directly from Supabase
export SUPABASE_DB_URL="postgresql://..."
.venv/bin/python -m ml.explore --days 365
.venv/bin/python -m ml.train --days 365
```
