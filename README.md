# Log

A GLP-1 and health tracker built on top of the private `log` schema in Supabase project `qnbshmenmurdaogslmrj` (`supabase/`):

- **iPhone app (`ios-app/`):** native SwiftUI app (embedded web/Capacitor code was removed on Nov 26, 2026). Features, build, and install instructions are in [`ios-app/README.md`](ios-app/README.md#features).
- **Web dashboard (`web/`):** authenticated web app supporting email/password sign-in (`log-auth`) and the owner passcode, backed by `log-dashboard` and `log-write` (unit tests in `tests/web/`).
- **ML pipeline (`ml/`):** local Python pipeline (`features.py`, `train.py`, `predict.py`, `explore.py`, tests in `ml/test_pipeline.py`) that trains on `log.ml_daily_features` and publishes next-day sleep-crash risk, predicted HRV, plain-English drivers, and verified personal patterns to `log.ml_predictions`.
- **Daily context sync (`scripts/sync_daily_context.py`):** syncs daily external context (DFW weather and barometric pressure delta) into `log.daily_context`.
- **Supabase backend (`supabase/`):** Edge Functions (`supabase/functions/`) and versioned SQL migrations (`supabase/migrations/`).

Do not put passcodes, access tokens, API keys or other secrets in this repo; it's public. Tests and CI screenshots run on made-up data only (`ios-app/ios/screenshots/demo.json`, `ios-app/ios/App/LogNative/Tests`, `tests/web/`, `ml/test_pipeline.py`).

Times follow each account's time zone (the original log is America/Chicago). Meal macros may be estimates. Drug level is a half-life model (tirzepatide 5 days / 120 hours, retatrutide 6 days / 144 hours), not a lab measurement. The iPhone app and the web dashboard count the retatrutide switch from the first logged retatrutide dose, then from `profile.settings.switchOn` when no dose is logged yet. A later dose does not move that date. The seeded protocol `started_on` of 2026-12-06 matches the first logged dose.

Calorie and protein targets come from active `log.goals` rows (`kind` `calories` / `protein`, set with `goal_set`).

## Endpoints

`log-dashboard`, `log-write`, `health-meals`, and `office-report` take a signed-in session (`Authorization: Bearer`, from `log-auth`) or the original log's `x-log-passcode` / `x-log-token`. The passcode and the bot token must match the `LOG_APP_PASSCODE` and `LOG_DASHBOARD_TOKEN` function secrets. Failed auth waits 600ms and returns 401. Both the iPhone app and the web dashboard call them directly. `p_user` is the signed-in account, or null for the owner (passcode or bot token).

| Function | Method | URL | Role |
| --- | --- | --- | --- |
| `log-auth` | POST | `https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/log-auth` | Server-side proxy to Supabase Auth so clients never embed a Supabase key. Actions: `signup`, `signin`, `refresh`, `google_url`, `google_finish`, `apple_finish`, `reset`, `signout`, `me`, and passcode-gated `claim`. |
| `log-dashboard` | GET | `https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/log-dashboard` | Read-only. Calls `public.log_dashboard_payload_for(p_user)` and returns that user's JSON (`as_of`, meals, weights, doses, daily_totals, weekly_summary, daily_health, health_metrics, workouts, workout_count, run_weeks, health_span, checkins, side_effects, food_thoughts, protocol, dose_plan, vials, measurements, profile, regimens, goals, ml_prediction). Adds `account` and signed `progress_photos`. |
| `log-write` | POST | `https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/log-write` | Body: `{ "action": "<name>", "payload": { ... } }`. Calls that action's `*_for` RPC, except `progress_photo_sign` (upload URL only). |
| `health-meals` | PATCH, legacy POST | `https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/health-meals` | Syncs meals written to Apple Health (e.g. MyFitnessPal) for a `[from, to]` date range via `public.log_health_meals_merge_for`. Missing items and nutrients are preserved because Apple Health can hide them when read access changes. A meal removed in the source app can be removed from Log’s meal history. |
| `office-report` | GET | `https://qnbshmenmurdaogslmrj.supabase.co/functions/v1/office-report` | Read-only. Returns the owner's `log.office_visits` rows for the last 8 weeks via `public.log_office_visits_for`. |

`log-write` actions (`log_write_for`, except the RPCs named below and `progress_photo_sign`):

- `checkin_upsert` — upsert today’s (or `day`) check-in for this user; merges provided fields so a 3-tap does not wipe a deep check-in
- `earn_it` — `{ earned: true|false, day? }`
- `weigh_in` — insert `{ weight_lb, measured_at?, notes? }`
- `weight_update` — update one of this user's weigh-ins `{ id, weight_lb, measured_at?, notes? }` via `public.log_weight_update_for`
- `weight_delete` — remove one of this user's weigh-ins by `{ id }` via `public.log_weight_delete_for`
- `dose_log` — insert `{ compound, dose_mg, units?, site?, skipped?, taken_at?, notes? }`; updates `protocol.next_site` after a real shot
- `dose_update` — change one of this user's doses: `{ id, compound, dose_mg, units?, site?, skipped?, taken_at?, notes? }`; `not_found` for an id that is not theirs
- `dose_delete` — remove one of this user's doses by `{ id }`; `not_found` for an id that is not theirs
- `side_effect_upsert` — upsert `{ effect, severity, recorded_on?, notes? }` on `(user_id, recorded_on, effect)`
- `side_effect_delete` — remove one of this user's side-effect entries by `{ id }` via `public.log_side_effect_delete_for`
- `measurement` — insert `{ metric, value, unit?, measured_at?, notes? }`
- `measurement_delete` — remove one of this user's measurements by `{ id }` via `public.log_measurement_delete_for`
- `vial_start` — insert a vial (`total_mg` or `total_units` required)
- `vial_stock` — add a sealed vial (`{ compound, total_mg?/total_units?, label?, concentration_mg_per_ml?, expired_on?, notes? }`) via `public.log_vial_stock_for`; no `started_on`/`opened_at`
- `vial_update` — change a vial (`{ id, compound, total_mg?, remaining_mg?, total_units?, remaining_units?, concentration_mg_per_ml?, expired_on?, label?, notes?, opened? }`) via `public.log_vial_update_for`; `opened: true` starts it today, `false` puts it back to sealed
- `profile_update` — update this user's profile (`start_weight_lb`, `goal_weight_lb`, `height_in`)
- `goal_set` — `{ kind: calories|protein, target }`; marks the current active target of that kind `retired` and inserts the new one (no-op if unchanged)
- `food_thought` — insert a one-tap "thinking about food" `{ strength?: 1–3, at?, note? }` into `log.food_thoughts`
- `food_thought_delete` — remove one of this user's food-thought entries by `{ id }` via `public.log_food_thought_delete_for`
- `health_sync` — from the iPhone app: `days` (upsert into `log.daily_health` on `(user_id, day)`; fields not sent are kept), `weights`, `body` (`body_fat_pct`, `lean_mass_lb` into `log.measurements`) and `workouts`, skipping anything already logged at the same time
- `health_metrics` — `{ metrics: [{ day, metric, value, unit? }] }` (up to 800), upserted on `(user_id, day, metric)` by `public.log_health_metrics_for(uuid, jsonb)`
- `meal_log` — insert one meal's items `{ meal_type?, eaten_at?, items: [{ item, calories?, ... }] }` via `public.log_meal_for`
- `meal_update` — update one of this user's meal rows `{ id, item?, meal_type?, eaten_at?, quantity?, calories?, protein_g?, carbs_g?, fat_g?, fiber_g?, notes? }` via `public.log_meal_update_for`
- `meal_delete` — remove one of this user's meal rows by `{ id }` via `public.log_meal_delete_for`
- `workout_log` — manually log a workout `{ activity, duration_min, started_at?, distance_mi?, active_kcal?, avg_hr?, max_hr?, indoor? }` via `public.log_workout_log_for`
- `workout_delete` — remove one of this user's workouts by `{ id }` via `public.log_workout_delete_for`
- `account_setup` — this user's name, time zone, weights, height, and `settings` via `public.log_account_setup_for`
- `regimen_set` — insert a schedule `{ compound, dose_mg, every_days?, days_on?, days_off?, start_on?, end_on? }` via `public.log_regimen_set_for`
- `regimen_end` — `{ id }`; sets that regimen `done` (the row stays) via `public.log_regimen_end_for`
- `progress_photo_sign` — signed upload URL for a jpeg in the private `progress-photos` bucket; no row yet
- `progress_photo_save` — record the uploaded object `{ path, weight_lb, ... }` via `public.log_progress_photo_save_for`
- `progress_photo_delete` — `{ id }`; deletes the row and the object via `public.log_progress_photo_delete_for`

Allowed injection sites: `Abd LR`, `Abd LL`, `Abd UR`, `Abd UL`, `Love L`, `Love R`. Compounds: `tirzepatide`, `retatrutide`, `semaglutide`, `tesamorelin` (`log.dose_plan` is the weekly GLP-1 sheet and does not include tesamorelin).

The reconstitution calculator is client-side only and does not write.

## Schema (`log`)

Core tables:

- `log.meals` — `eaten_at`, `meal_type`, `item`, `quantity`, `calories`, `protein_g`, `carbs_g`, `fat_g`, `fiber_g`, `source`, `notes`, `logged_by`
- `log.weights` — `measured_at`, `weight_lb`, `notes`
- `log.doses` — `taken_at`, `compound`, `dose_mg`, `units`, `notes`, plus `site` (text) and `skipped` (bool, default false)
- `log.daily_health`, `log.workouts`
- `log.checkins` — PK `(user_id, day)` (the account's time zone). `ate_vs_usual` / `moved_vs_usual` (`less`\|`usual`\|`more`), `dose_feel` (`strong`\|`fading`\|`not_feeling_it`), `mood` / `food_noise` / `energy` / `sleep_quality` (1–10), `sleep_hours`, `exercise_minutes`, `steps`, `resting_hr`, `active_calories`, `earned` (Earn It), `notes`, `source`, `logged_by`, `checked_in_at`
- `log.side_effects` — `recorded_on`, `recorded_at`, `effect`, `severity` (1–10), `notes`; unique `(user_id, recorded_on, effect)`
- `log.protocol` — `compound`, `display_name`, `typical_dose_mg`, `units`, `frequency`, `status` (`active`\|`paused`\|`retired`\|`as_needed`), `half_life_hours`, `started_on`, `next_site`, `notes`. Seeded: tirzepatide 3 mg weekly, active, 120 h, started 2026-11-02; retatrutide planned 2026-12-06, paused, 144 h, 25 units = 2.5 mg at 10 mg/mL (the first step of `log.dose_plan`)
- `log.vials` — inventory for supply runway (`total_` / `remaining_` mg or units, concentration, expiry)
- `log.measurements` — `measured_at`, `metric`, `value`, `unit`
- `log.profile` — one row per `user_id`: `start_weight_lb`, `goal_weight_lb`, `height_in`, `time_zone`, `display_name`, `settings`
- `log.goals` — optional targets; a weight goal of 235 lb by 2027-01-01 is seeded
- `log.progress_photos` — weigh-in photo metadata. Bytes live in the private `progress-photos` bucket; clients only get a short-lived signed URL (`supabase/functions/_shared/progress_photos.ts`)
- `log.regimen` — repeating schedule per user: compound, dose, `every_days`, optional `days_on` / `days_off`, `start_on` / `end_on`, `status` (`planned`\|`active`\|`paused`\|`done`)
- `log.food_thoughts` — `thought_at`, `strength` (1 passing thought, 2 strong pull, 3 craving), `note`
- `log.dose_plan` — PK `(user_id, planned_on)`: the planned weekly doses from the titration sheet in Drive (last tirzepatide week Nov 29, then retatrutide weeks 1–26, Dec 6 2026 to May 30 2027, 130 mg): `week`, `compound`, `dose_mg`, `units`, `vial_draw`, `notes`. Planned only; taken doses stay in `log.doses`.
- `log.health_metrics` — PK `(user_id, day, metric)`: every other daily Apple Health number (`value`, `unit`, `source`, `updated_at`). Metrics: `heart_rate_avg` / `_min` / `_max`, `respiratory_rate`, `spo2_avg` / `_min`, `bp_systolic` / `bp_diastolic`, `glucose_avg` / `_min` / `_max`, `body_temp_f`, `basal_temp_f`, `wrist_temp_f`, `sleep_in_bed_h`, `sleep_core_min`, `sleep_deep_min`, `sleep_rem_min`, `sleep_awake_min`, `basal_kcal`, `total_kcal`, `dietary_kcal`, `water_oz`, `flights`, `cycling_mi`, `mindful_min`, `state_of_mind`, `height_in`
- `log.daily_context` — PK `day`: external daily context populated by `scripts/sync_daily_context.py` (DFW weather, humidity, precipitation, wind, barometric pressure and 24h delta)
- `log.ml_predictions` — PK `day`: daily ML forecasts produced by `ml/predict.py` (`sleep_crash_prob`, `sleep_crash_level`, `predicted_hrv_ms`, `hrv_baseline_28d`, `predicted_weight_delta_7d`, `drivers`, `patterns`, `model_metrics`, `generated_at`)
- `log.office_visits`, `log.home_visits`, `log.gym_visits` — owner visit tracking tables (`arrived_at`, `left_at`, `minutes`; partial unique index enforces at most one open visit at a time)

Views:

- `log.daily_totals`, `log.weekly_summary` — nutrition and weight rollups
- `log.daily_eating_window` — daily meal timing, eating window hours, overnight fast hours, late-night calories, and protein density
- `log.daily_glp1_level` — daily estimated GLP-1 serum levels from the half-life model
- `log.daily_training_load` — rolling acute/chronic training load and ACWR
- `log.ml_daily_features` — unified daily feature view joining health, meals, doses, training load, eating window, and `log.daily_context` for `ml/`

The dashboard payload also carries `food_thoughts` (last 180 days), `health_metrics` (`{ metric: [[day, value], ...] }`, last 120 days), `dose_plan` (every planned dose), `regimens`, and the latest `ml_prediction`.

All `log` tables have RLS enabled; user-scoped tables enforce `user_id` ownership, while owner-only visit tables (`*_visits`) are read via owner-gated RPCs. Privileges are for `service_role` / `postgres` only. The Data API does not expose schema `log`. The Edge Functions call `SECURITY DEFINER` `*_for` RPCs: `log_dashboard_payload_for`, `log_write_for`, `log_health_metrics_for`, `log_health_meals_sync_for`, `log_office_visits_for`, `log_meal_for`, `log_meal_update_for`, `log_meal_delete_for`, `log_weight_update_for`, `log_weight_delete_for`, `log_food_thought_delete_for`, `log_side_effect_delete_for`, `log_measurement_delete_for`, `log_workout_log_for`, `log_workout_delete_for`, `log_vial_stock_for`, `log_vial_update_for`, `log_account_setup_for`, `log_regimen_set_for`, `log_regimen_end_for`, `log_progress_photos_for`, `log_progress_photo_save_for`, `log_progress_photo_delete_for`.

## Write rules (for Log, Claude, or the app)

All writes are scoped to the authenticated user's own rows. Standard actions include inserts/upserts, user-scoped edits (`meal_update`, `weight_update`, `dose_update`, `vial_update`, `checkin_upsert`, `side_effect_upsert`, `profile_update`, `account_setup`, `goal_set`), and explicit user-scoped deletes (`meal_delete`, `weight_delete`, `dose_delete`, `side_effect_delete`, `measurement_delete`, `food_thought_delete`, `workout_delete`, and `progress_photo_delete` which also removes the private storage object). `regimen_end` marks a regimen `done` without removing the row. Never run DDL from a logging session. After a write, confirm in one line what was logged.
