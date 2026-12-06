-- 2026-12-05: Derived health signal views (eating window, GLP-1 serum level,
-- rolling training load / ACWR, unified ML daily feature view) and
-- log.daily_context for DFW weather + Apple Calendar meeting load.

-- 1. Daily external context table (DFW weather, barometric pressure, calendar load)
CREATE TABLE IF NOT EXISTS log.daily_context (
  day date PRIMARY KEY,
  temp_max_f numeric,
  temp_min_f numeric,
  temp_mean_f numeric,
  humidity_mean_pct numeric,
  precip_in numeric,
  wind_max_mph numeric,
  pressure_mean_hpa numeric,
  pressure_delta_24h_hpa numeric,
  meeting_count integer,
  meeting_minutes integer,
  late_meeting_minutes integer,
  first_meeting_hour numeric,
  last_meeting_hour numeric,
  source text NOT NULL DEFAULT 'sync',
  updated_at timestamptz NOT NULL DEFAULT now(),
  user_id uuid DEFAULT log.current_user_id()
);

COMMENT ON TABLE log.daily_context IS
  'Daily external context (DFW weather, barometric pressure delta, Apple Calendar meeting load) for health correlation and ML features.';

ALTER TABLE log.daily_context ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON log.daily_context FROM PUBLIC;
REVOKE ALL ON log.daily_context FROM anon, authenticated;

-- 2. Eating window, overnight fast, late-night calories, and protein density
CREATE OR REPLACE VIEW log.daily_eating_window
WITH (security_invoker = true) AS
WITH daily_meals AS (
  SELECT
    (eaten_at AT TIME ZONE 'America/Chicago')::date AS day,
    COUNT(*)::integer AS meal_count,
    ROUND(SUM(COALESCE(calories, 0))::numeric, 1) AS calories,
    ROUND(SUM(COALESCE(protein_g, 0))::numeric, 1) AS protein_g,
    ROUND(SUM(COALESCE(carbs_g, 0))::numeric, 1) AS carbs_g,
    ROUND(SUM(COALESCE(fat_g, 0))::numeric, 1) AS fat_g,
    ROUND(SUM(COALESCE(fiber_g, 0))::numeric, 1) AS fiber_g,
    MIN(eaten_at) AS first_meal_at,
    MAX(eaten_at) AS last_meal_at,
    ROUND(
      EXTRACT(HOUR FROM MIN(eaten_at AT TIME ZONE 'America/Chicago'))
      + EXTRACT(MINUTE FROM MIN(eaten_at AT TIME ZONE 'America/Chicago')) / 60.0,
      2
    ) AS first_meal_hour,
    ROUND(
      EXTRACT(HOUR FROM MAX(eaten_at AT TIME ZONE 'America/Chicago'))
      + EXTRACT(MINUTE FROM MAX(eaten_at AT TIME ZONE 'America/Chicago')) / 60.0,
      2
    ) AS last_meal_hour,
    ROUND(
      SUM(
        CASE
          WHEN EXTRACT(HOUR FROM (eaten_at AT TIME ZONE 'America/Chicago')) >= 21
            THEN COALESCE(calories, 0)
          ELSE 0
        END
      )::numeric,
      1
    ) AS late_calories
  FROM log.meals
  GROUP BY 1
)
SELECT
  day,
  meal_count,
  calories,
  protein_g,
  carbs_g,
  fat_g,
  fiber_g,
  first_meal_at,
  last_meal_at,
  first_meal_hour,
  last_meal_hour,
  ROUND(EXTRACT(EPOCH FROM (last_meal_at - first_meal_at)) / 3600.0, 2) AS eating_window_hours,
  CASE
    WHEN LAG(day) OVER (ORDER BY day) = day - 1 THEN
      ROUND(
        GREATEST(
          0,
          EXTRACT(EPOCH FROM (first_meal_at - LAG(last_meal_at) OVER (ORDER BY day))) / 3600.0
        ),
        2
      )
    ELSE NULL
  END AS overnight_fast_hours,
  late_calories,
  CASE
    WHEN calories > 0 THEN ROUND((protein_g / calories) * 1000.0, 1)
    ELSE NULL
  END AS protein_per_1000_kcal
FROM daily_meals;

REVOKE ALL ON log.daily_eating_window FROM PUBLIC;
REVOKE ALL ON log.daily_eating_window FROM anon, authenticated;

-- 3. Estimated daily GLP-1 active serum level using compound half-lives
CREATE OR REPLACE VIEW log.daily_glp1_level
WITH (security_invoker = true) AS
WITH dose_bounds AS (
  SELECT
    MIN((taken_at AT TIME ZONE 'America/Chicago')::date) AS first_day,
    ((now() AT TIME ZONE 'America/Chicago')::date + 7) AS last_day
  FROM log.doses
  WHERE NOT COALESCE(skipped, false)
    AND dose_mg IS NOT NULL
),
calendar AS (
  SELECT gs::date AS day
  FROM dose_bounds,
       LATERAL generate_series(first_day, last_day, interval '1 day') AS gs
  WHERE first_day IS NOT NULL
),
doses_with_hl AS (
  SELECT
    d.taken_at,
    (d.taken_at AT TIME ZONE 'America/Chicago')::date AS dose_day,
    d.compound,
    d.dose_mg,
    COALESCE(p.half_life_hours, 120.0)::numeric AS half_life_hours
  FROM log.doses d
  LEFT JOIN log.protocol p ON lower(p.compound) = lower(d.compound)
  WHERE NOT COALESCE(d.skipped, false)
    AND d.dose_mg IS NOT NULL
)
SELECT
  c.day,
  (c.day - MAX(d.dose_day))::integer AS days_since_last_dose,
  (ARRAY_AGG(d.compound ORDER BY d.taken_at DESC))[1] AS last_compound,
  (ARRAY_AGG(d.dose_mg ORDER BY d.taken_at DESC))[1] AS last_dose_mg,
  ROUND(
    SUM(
      d.dose_mg * POWER(
        0.5::double precision,
        GREATEST(
          0.0,
          EXTRACT(EPOCH FROM (((c.day::timestamp + time '12:00') AT TIME ZONE 'America/Chicago') - d.taken_at)) / 3600.0
        ) / d.half_life_hours::double precision
      )
    )::numeric,
    3
  ) AS est_serum_mg
FROM calendar c
JOIN doses_with_hl d
  ON d.dose_day <= c.day
GROUP BY c.day;

REVOKE ALL ON log.daily_glp1_level FROM PUBLIC;
REVOKE ALL ON log.daily_glp1_level FROM anon, authenticated;

-- 4. Rolling training load & Acute:Chronic Workload Ratio (ACWR)
CREATE OR REPLACE VIEW log.daily_training_load
WITH (security_invoker = true) AS
WITH workout_daily AS (
  SELECT
    (started_at AT TIME ZONE 'America/Chicago')::date AS day,
    COUNT(*)::integer AS workout_count,
    ROUND(SUM(COALESCE(duration_min, 0))::numeric, 1) AS workout_minutes,
    ROUND(SUM(COALESCE(active_kcal, 0))::numeric, 1) AS workout_kcal
  FROM log.workouts
  GROUP BY 1
),
base AS (
  SELECT
    h.day,
    COALESCE(w.workout_count, 0) AS workout_count,
    COALESCE(w.workout_minutes, h.exercise_min::numeric, 0) AS workout_minutes,
    COALESCE(h.active_kcal, w.workout_kcal, 0) AS active_kcal,
    ROUND(
      (COALESCE(w.workout_minutes, h.exercise_min::numeric, 0)
       + COALESCE(h.active_kcal, w.workout_kcal, 0) / 10.0)::numeric,
      2
    ) AS raw_load
  FROM log.daily_health h
  LEFT JOIN workout_daily w ON w.day = h.day
),
rolled AS (
  SELECT
    day,
    workout_count,
    workout_minutes,
    active_kcal,
    raw_load,
    ROUND(AVG(raw_load) OVER (ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 2) AS acute_load_7d,
    ROUND(AVG(raw_load) OVER (ORDER BY day ROWS BETWEEN 27 PRECEDING AND CURRENT ROW), 2) AS chronic_load_28d
  FROM base
)
SELECT
  day,
  workout_count,
  workout_minutes,
  active_kcal,
  raw_load,
  acute_load_7d,
  chronic_load_28d,
  CASE
    WHEN chronic_load_28d > 0 THEN ROUND(acute_load_7d / chronic_load_28d, 3)
    ELSE NULL
  END AS acwr
FROM rolled;

REVOKE ALL ON log.daily_training_load FROM PUBLIC;
REVOKE ALL ON log.daily_training_load FROM anon, authenticated;

-- 5. Unified ML daily feature view joining all health, dose, meal, and context signals
CREATE OR REPLACE VIEW log.ml_daily_features
WITH (security_invoker = true) AS
WITH hm AS (
  SELECT
    day,
    MAX(value) FILTER (WHERE metric = 'basal_kcal') AS basal_kcal,
    MAX(value) FILTER (WHERE metric = 'respiratory_rate') AS respiratory_rate,
    MAX(value) FILTER (WHERE metric = 'spo2_avg') AS spo2_avg,
    MAX(value) FILTER (WHERE metric = 'wrist_temp_f') AS wrist_temp_f,
    MAX(value) FILTER (WHERE metric = 'sleep_rem_min') AS sleep_rem_min,
    MAX(value) FILTER (WHERE metric = 'sleep_deep_min') AS sleep_deep_min,
    MAX(value) FILTER (WHERE metric = 'sleep_core_min') AS sleep_core_min,
    MAX(value) FILTER (WHERE metric = 'sleep_awake_min') AS sleep_awake_min,
    MAX(value) FILTER (WHERE metric = 'sleep_bedtime_hour') AS sleep_bedtime_hour,
    MAX(value) FILTER (WHERE metric = 'sleep_wake_hour') AS sleep_wake_hour,
    MAX(value) FILTER (WHERE metric = 'daylight_min') AS daylight_min,
    MAX(value) FILTER (WHERE metric = 'hr_recovery_1min_bpm') AS hr_recovery_1min_bpm,
    MAX(value) FILTER (WHERE metric = 'walking_hr_avg') AS walking_hr_avg,
    MAX(value) FILTER (WHERE metric = 'running_speed_mph') AS running_speed_mph,
    MAX(value) FILTER (WHERE metric = 'running_power_w') AS running_power_w,
    MAX(value) FILTER (WHERE metric = 'dietary_caffeine_mg') AS dietary_caffeine_mg,
    MAX(value) FILTER (WHERE metric = 'dietary_sodium_mg') AS dietary_sodium_mg,
    MAX(value) FILTER (WHERE metric = 'dietary_sugar_g') AS dietary_sugar_g,
    MAX(value) FILTER (WHERE metric = 'alcohol_drinks') AS alcohol_drinks,
    MAX(value) FILTER (WHERE metric = 'whoop_hrv_rmssd_ms') AS whoop_hrv_rmssd_ms,
    MAX(value) FILTER (WHERE metric = 'whoop_stress') AS whoop_stress
  FROM log.health_metrics
  GROUP BY day
),
wt AS (
  SELECT
    (measured_at AT TIME ZONE 'America/Chicago')::date AS day,
    ROUND(AVG(weight_lb)::numeric, 2) AS weight_lb
  FROM log.weights
  GROUP BY 1
),
comp AS (
  SELECT
    (measured_at AT TIME ZONE 'America/Chicago')::date AS day,
    MAX(value) FILTER (WHERE metric = 'body_fat_pct') AS body_fat_pct,
    MAX(value) FILTER (WHERE metric = 'lean_mass_lb') AS lean_mass_lb
  FROM log.measurements
  GROUP BY 1
),
office AS (
  SELECT
    (arrived_at AT TIME ZONE 'America/Chicago')::date AS day,
    SUM(COALESCE(minutes, 0))::integer AS office_minutes
  FROM log.office_visits
  GROUP BY 1
),
gym AS (
  SELECT
    (arrived_at AT TIME ZONE 'America/Chicago')::date AS day,
    SUM(COALESCE(minutes, 0))::integer AS gym_minutes
  FROM log.gym_visits
  GROUP BY 1
),
se AS (
  SELECT
    recorded_on AS day,
    COUNT(*)::integer AS side_effect_count,
    MAX(severity)::integer AS max_side_effect_severity
  FROM log.side_effects
  GROUP BY 1
)
SELECT
  h.day,
  EXTRACT(DOW FROM h.day)::integer AS day_of_week,
  h.steps,
  h.distance_mi,
  h.active_kcal,
  h.exercise_min,
  h.stand_hours,
  h.resting_hr,
  h.hrv_ms,
  h.vo2max,
  h.sleep_hours,
  h.sleep_hr,
  h.sedentary_hr,
  h.hr_min,
  h.hr_max,
  wt.weight_lb,
  comp.body_fat_pct,
  comp.lean_mass_lb,
  hm.basal_kcal,
  hm.respiratory_rate,
  hm.spo2_avg,
  hm.wrist_temp_f,
  hm.sleep_rem_min,
  hm.sleep_deep_min,
  hm.sleep_core_min,
  hm.sleep_awake_min,
  hm.sleep_bedtime_hour,
  hm.sleep_wake_hour,
  hm.daylight_min,
  hm.hr_recovery_1min_bpm,
  hm.walking_hr_avg,
  hm.running_speed_mph,
  hm.running_power_w,
  hm.dietary_caffeine_mg,
  hm.dietary_sodium_mg,
  hm.dietary_sugar_g,
  hm.alcohol_drinks,
  hm.whoop_hrv_rmssd_ms,
  hm.whoop_stress,
  ew.meal_count,
  ew.calories AS meal_calories,
  ew.protein_g AS meal_protein_g,
  ew.carbs_g AS meal_carbs_g,
  ew.fat_g AS meal_fat_g,
  ew.fiber_g AS meal_fiber_g,
  ew.first_meal_hour,
  ew.last_meal_hour,
  ew.eating_window_hours,
  ew.overnight_fast_hours,
  ew.late_calories,
  ew.protein_per_1000_kcal,
  g.days_since_last_dose,
  g.last_compound,
  g.last_dose_mg,
  g.est_serum_mg,
  tl.workout_count,
  tl.workout_minutes,
  tl.raw_load,
  tl.acute_load_7d,
  tl.chronic_load_28d,
  tl.acwr,
  c.temp_max_f,
  c.temp_min_f,
  c.temp_mean_f,
  c.humidity_mean_pct,
  c.precip_in,
  c.wind_max_mph,
  c.pressure_mean_hpa,
  c.pressure_delta_24h_hpa,
  c.meeting_count,
  c.meeting_minutes,
  c.late_meeting_minutes,
  c.first_meeting_hour,
  c.last_meeting_hour,
  ci.food_noise,
  ci.energy,
  ci.mood,
  ci.sleep_quality,
  (o.day IS NOT NULL) AS office_day,
  COALESCE(o.office_minutes, 0) AS office_minutes,
  (gm.day IS NOT NULL) AS gym_day,
  COALESCE(gm.gym_minutes, 0) AS gym_minutes,
  COALESCE(se.side_effect_count, 0) AS side_effect_count,
  se.max_side_effect_severity
FROM log.daily_health h
LEFT JOIN hm ON hm.day = h.day
LEFT JOIN wt ON wt.day = h.day
LEFT JOIN comp ON comp.day = h.day
LEFT JOIN log.daily_eating_window ew ON ew.day = h.day
LEFT JOIN log.daily_glp1_level g ON g.day = h.day
LEFT JOIN log.daily_training_load tl ON tl.day = h.day
LEFT JOIN log.daily_context c ON c.day = h.day
LEFT JOIN log.checkins ci ON ci.day = h.day
LEFT JOIN office o ON o.day = h.day
LEFT JOIN gym gm ON gm.day = h.day
LEFT JOIN se ON se.day = h.day;

REVOKE ALL ON log.ml_daily_features FROM PUBLIC;
REVOKE ALL ON log.ml_daily_features FROM anon, authenticated;
