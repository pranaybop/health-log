-- 2026-12-06: Code review security, multi-tenant isolation, migration reconciliation,
-- and performance hardening.
--
-- Addresses:
--   1. Multi-tenant PKs (user_id, day) on log.ml_predictions and log.daily_context
--   2. Multi-tenant + timezone-aware derived views (daily_eating_window, daily_glp1_level,
--      daily_training_load, ml_daily_features) with bounded GLP-1 lookback
--   3. security_invoker = true on daily_totals & weekly_summary; REVOKE on visit tables
--   4. Reconciled log_health_meals_sync_for (sargable + hoisted MFP days) and
--      log_office_visits_for (preserving office/home/gym + open visits on fresh resets)
--   5. Lock-free read path in log_claim_owner (FOR UPDATE only when p_by_passcode is true)
--   6. Progress photo user-scoped paths, lookup-before-delete helper, and dashboard ETag sig
--   7. Partial unique index on active log.goals, advisory lock on health_sync,
--      settings size cap, NULLIF macro casts, boolean cast guards, timestamp bounds,
--      backdated dose_log next_site guard, and Edge Function rate-limit store.

-- ---------------------------------------------------------------------------
-- 1. Multi-tenant PKs on log.ml_predictions and log.daily_context
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_owner uuid;
  v_pk text;
BEGIN
  SELECT user_id INTO v_owner FROM log.owner WHERE singleton LIMIT 1;

  IF v_owner IS NOT NULL THEN
    UPDATE log.ml_predictions SET user_id = v_owner WHERE user_id IS NULL;
    UPDATE log.daily_context SET user_id = v_owner WHERE user_id IS NULL;
  END IF;

  ALTER TABLE log.ml_predictions
    ALTER COLUMN user_id SET DEFAULT log.current_user_id(),
    ALTER COLUMN user_id SET NOT NULL;

  SELECT conname INTO v_pk
  FROM pg_constraint
  WHERE conrelid = 'log.ml_predictions'::regclass AND contype = 'p';
  IF v_pk IS NOT NULL THEN
    EXECUTE format('ALTER TABLE log.ml_predictions DROP CONSTRAINT %I', v_pk);
  END IF;
  ALTER TABLE log.ml_predictions ADD PRIMARY KEY (user_id, day);

  ALTER TABLE log.daily_context
    ALTER COLUMN user_id SET DEFAULT log.current_user_id(),
    ALTER COLUMN user_id SET NOT NULL;

  SELECT conname INTO v_pk
  FROM pg_constraint
  WHERE conrelid = 'log.daily_context'::regclass AND contype = 'p';
  IF v_pk IS NOT NULL THEN
    EXECUTE format('ALTER TABLE log.daily_context DROP CONSTRAINT %I', v_pk);
  END IF;
  ALTER TABLE log.daily_context ADD PRIMARY KEY (user_id, day);
END $$;

-- ---------------------------------------------------------------------------
-- 2. Explicit privilege revocation on visit tables & security_invoker on views
-- ---------------------------------------------------------------------------
REVOKE ALL ON log.office_visits, log.home_visits, log.gym_visits FROM PUBLIC, anon, authenticated;

ALTER VIEW log.daily_totals SET (security_invoker = true);
ALTER VIEW log.weekly_summary SET (security_invoker = true);
REVOKE ALL ON log.daily_totals, log.weekly_summary FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Multi-tenant, timezone-aware derived views (20261205 hardening)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW log.daily_eating_window
WITH (security_invoker = true) AS
WITH u AS MATERIALIZED (
  SELECT log.current_user_id() AS id, log.current_tz() AS tz
),
daily_meals AS (
  SELECT
    (m.eaten_at AT TIME ZONE u.tz)::date AS day,
    COUNT(*)::integer AS meal_count,
    ROUND(SUM(COALESCE(m.calories, 0))::numeric, 1) AS calories,
    ROUND(SUM(COALESCE(m.protein_g, 0))::numeric, 1) AS protein_g,
    ROUND(SUM(COALESCE(m.carbs_g, 0))::numeric, 1) AS carbs_g,
    ROUND(SUM(COALESCE(m.fat_g, 0))::numeric, 1) AS fat_g,
    ROUND(SUM(COALESCE(m.fiber_g, 0))::numeric, 1) AS fiber_g,
    MIN(m.eaten_at) AS first_meal_at,
    MAX(m.eaten_at) AS last_meal_at,
    ROUND(
      EXTRACT(HOUR FROM MIN(m.eaten_at AT TIME ZONE u.tz))
      + EXTRACT(MINUTE FROM MIN(m.eaten_at AT TIME ZONE u.tz)) / 60.0,
      2
    ) AS first_meal_hour,
    ROUND(
      EXTRACT(HOUR FROM MAX(m.eaten_at AT TIME ZONE u.tz))
      + EXTRACT(MINUTE FROM MAX(m.eaten_at AT TIME ZONE u.tz)) / 60.0,
      2
    ) AS last_meal_hour,
    ROUND(
      SUM(
        CASE
          WHEN EXTRACT(HOUR FROM (m.eaten_at AT TIME ZONE u.tz)) >= 21
            THEN COALESCE(m.calories, 0)
          ELSE 0
        END
      )::numeric,
      1
    ) AS late_calories
  FROM log.meals m
  CROSS JOIN u
  WHERE m.user_id = u.id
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

REVOKE ALL ON log.daily_eating_window FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE VIEW log.daily_glp1_level
WITH (security_invoker = true) AS
WITH u AS MATERIALIZED (
  SELECT log.current_user_id() AS id, log.current_tz() AS tz
),
dose_bounds AS (
  SELECT
    MIN((d.taken_at AT TIME ZONE u.tz)::date) AS first_day,
    ((now() AT TIME ZONE u.tz)::date + 7) AS last_day,
    u.tz
  FROM log.doses d
  CROSS JOIN u
  WHERE d.user_id = u.id
    AND NOT COALESCE(d.skipped, false)
    AND d.dose_mg IS NOT NULL
  GROUP BY u.tz
),
calendar AS (
  SELECT gs::date AS day, dose_bounds.tz
  FROM dose_bounds,
       LATERAL generate_series(first_day, last_day, interval '1 day') AS gs
  WHERE first_day IS NOT NULL
),
doses_with_hl AS (
  SELECT
    d.taken_at,
    (d.taken_at AT TIME ZONE u.tz)::date AS dose_day,
    d.compound,
    d.dose_mg,
    COALESCE(p.half_life_hours, 120.0)::numeric AS half_life_hours
  FROM log.doses d
  CROSS JOIN u
  LEFT JOIN log.protocol p
    ON p.user_id = d.user_id AND lower(p.compound) = lower(d.compound)
  WHERE d.user_id = u.id
    AND NOT COALESCE(d.skipped, false)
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
          EXTRACT(EPOCH FROM (((c.day::timestamp + time '12:00') AT TIME ZONE c.tz) - d.taken_at)) / 3600.0
        ) / d.half_life_hours::double precision
      )
    )::numeric,
    3
  ) AS est_serum_mg
FROM calendar c
JOIN doses_with_hl d
  ON d.dose_day <= c.day
 AND d.dose_day >= c.day - 60
GROUP BY c.day;

REVOKE ALL ON log.daily_glp1_level FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE VIEW log.daily_training_load
WITH (security_invoker = true) AS
WITH u AS MATERIALIZED (
  SELECT log.current_user_id() AS id, log.current_tz() AS tz
),
workout_daily AS (
  SELECT
    (w.started_at AT TIME ZONE u.tz)::date AS day,
    COUNT(*)::integer AS workout_count,
    ROUND(SUM(COALESCE(w.duration_min, 0))::numeric, 1) AS workout_minutes,
    ROUND(SUM(COALESCE(w.active_kcal, 0))::numeric, 1) AS workout_kcal
  FROM log.workouts w
  CROSS JOIN u
  WHERE w.user_id = u.id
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
  CROSS JOIN u
  LEFT JOIN workout_daily w ON w.day = h.day
  WHERE h.user_id = u.id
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

REVOKE ALL ON log.daily_training_load FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE VIEW log.ml_daily_features
WITH (security_invoker = true) AS
WITH u AS MATERIALIZED (
  SELECT
    log.current_user_id() AS id,
    log.current_tz() AS tz,
    (SELECT o.user_id FROM log.owner o WHERE o.singleton LIMIT 1) AS owner_id
),
hm AS (
  SELECT
    m.day,
    MAX(m.value) FILTER (WHERE m.metric = 'basal_kcal') AS basal_kcal,
    MAX(m.value) FILTER (WHERE m.metric = 'respiratory_rate') AS respiratory_rate,
    MAX(m.value) FILTER (WHERE m.metric = 'spo2_avg') AS spo2_avg,
    MAX(m.value) FILTER (WHERE m.metric = 'wrist_temp_f') AS wrist_temp_f,
    MAX(m.value) FILTER (WHERE m.metric = 'sleep_rem_min') AS sleep_rem_min,
    MAX(m.value) FILTER (WHERE m.metric = 'sleep_deep_min') AS sleep_deep_min,
    MAX(m.value) FILTER (WHERE m.metric = 'sleep_core_min') AS sleep_core_min,
    MAX(m.value) FILTER (WHERE m.metric = 'sleep_awake_min') AS sleep_awake_min,
    MAX(m.value) FILTER (WHERE m.metric = 'sleep_bedtime_hour') AS sleep_bedtime_hour,
    MAX(m.value) FILTER (WHERE m.metric = 'sleep_wake_hour') AS sleep_wake_hour,
    MAX(m.value) FILTER (WHERE m.metric = 'daylight_min') AS daylight_min,
    MAX(m.value) FILTER (WHERE m.metric = 'hr_recovery_1min_bpm') AS hr_recovery_1min_bpm,
    MAX(m.value) FILTER (WHERE m.metric = 'walking_hr_avg') AS walking_hr_avg,
    MAX(m.value) FILTER (WHERE m.metric = 'running_speed_mph') AS running_speed_mph,
    MAX(m.value) FILTER (WHERE m.metric = 'running_power_w') AS running_power_w,
    MAX(m.value) FILTER (WHERE m.metric = 'dietary_caffeine_mg') AS dietary_caffeine_mg,
    MAX(m.value) FILTER (WHERE m.metric = 'dietary_sodium_mg') AS dietary_sodium_mg,
    MAX(m.value) FILTER (WHERE m.metric = 'dietary_sugar_g') AS dietary_sugar_g,
    MAX(m.value) FILTER (WHERE m.metric = 'alcohol_drinks') AS alcohol_drinks,
    MAX(m.value) FILTER (WHERE m.metric = 'whoop_hrv_rmssd_ms') AS whoop_hrv_rmssd_ms,
    MAX(m.value) FILTER (WHERE m.metric = 'whoop_stress') AS whoop_stress
  FROM log.health_metrics m
  CROSS JOIN u
  WHERE m.user_id = u.id
  GROUP BY m.day
),
wt AS (
  SELECT
    (w.measured_at AT TIME ZONE u.tz)::date AS day,
    ROUND(AVG(w.weight_lb)::numeric, 2) AS weight_lb
  FROM log.weights w
  CROSS JOIN u
  WHERE w.user_id = u.id
  GROUP BY 1
),
comp AS (
  SELECT
    (m.measured_at AT TIME ZONE u.tz)::date AS day,
    MAX(m.value) FILTER (WHERE m.metric = 'body_fat_pct') AS body_fat_pct,
    MAX(m.value) FILTER (WHERE m.metric = 'lean_mass_lb') AS lean_mass_lb
  FROM log.measurements m
  CROSS JOIN u
  WHERE m.user_id = u.id
  GROUP BY 1
),
office AS (
  SELECT
    (v.arrived_at AT TIME ZONE u.tz)::date AS day,
    SUM(COALESCE(v.minutes, 0))::integer AS office_minutes
  FROM log.office_visits v
  CROSS JOIN u
  WHERE u.id = u.owner_id
  GROUP BY 1
),
gym AS (
  SELECT
    (v.arrived_at AT TIME ZONE u.tz)::date AS day,
    SUM(COALESCE(v.minutes, 0))::integer AS gym_minutes
  FROM log.gym_visits v
  CROSS JOIN u
  WHERE u.id = u.owner_id
  GROUP BY 1
),
se AS (
  SELECT
    s.recorded_on AS day,
    COUNT(*)::integer AS side_effect_count,
    MAX(s.severity)::integer AS max_side_effect_severity
  FROM log.side_effects s
  CROSS JOIN u
  WHERE s.user_id = u.id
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
CROSS JOIN u
LEFT JOIN hm ON hm.day = h.day
LEFT JOIN wt ON wt.day = h.day
LEFT JOIN comp ON comp.day = h.day
LEFT JOIN log.daily_eating_window ew ON ew.day = h.day
LEFT JOIN log.daily_glp1_level g ON g.day = h.day
LEFT JOIN log.daily_training_load tl ON tl.day = h.day
LEFT JOIN log.daily_context c ON c.user_id = u.id AND c.day = h.day
LEFT JOIN log.checkins ci ON ci.user_id = u.id AND ci.day = h.day
LEFT JOIN office o ON o.day = h.day
LEFT JOIN gym gm ON gm.day = h.day
LEFT JOIN se ON se.day = h.day
WHERE h.user_id = u.id;

REVOKE ALL ON log.ml_daily_features FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Partial unique index preventing concurrent duplicate active goals
-- ---------------------------------------------------------------------------
WITH ranked AS (
  SELECT id,
         ROW_NUMBER() OVER (PARTITION BY user_id, kind ORDER BY created_at DESC, id DESC) AS rn
  FROM log.goals
  WHERE status = 'active'
)
UPDATE log.goals g
SET status = 'retired'
FROM ranked r
WHERE g.id = r.id AND r.rn > 1;

CREATE UNIQUE INDEX IF NOT EXISTS goals_one_active_per_kind
  ON log.goals (user_id, kind)
  WHERE status = 'active';

-- ---------------------------------------------------------------------------
-- 5. Server-side rate limiting table & RPC (for Edge Functions)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS log.rate_limits (
  bucket_key text PRIMARY KEY,
  window_start timestamptz NOT NULL DEFAULT now(),
  hit_count integer NOT NULL DEFAULT 1
);

ALTER TABLE log.rate_limits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON log.rate_limits FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.log_rate_limit_check(
  p_key text,
  p_limit integer DEFAULT 20,
  p_window_sec integer DEFAULT 60
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'pg_temp'
AS $$
DECLARE
  v_now timestamptz := now();
  v_win interval := make_interval(secs => GREATEST(1, LEAST(COALESCE(p_window_sec, 60), 86400)));
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 20), 10000));
  v_row log.rate_limits%ROWTYPE;
  v_retry integer;
BEGIN
  IF p_key IS NULL OR btrim(p_key) = '' THEN
    RETURN jsonb_build_object('allowed', true, 'remaining', v_limit, 'retry_after', 0);
  END IF;

  INSERT INTO log.rate_limits (bucket_key, window_start, hit_count)
  VALUES (left(p_key, 200), v_now, 1)
  ON CONFLICT (bucket_key) DO UPDATE SET
    window_start = CASE
      WHEN log.rate_limits.window_start + v_win <= v_now THEN v_now
      ELSE log.rate_limits.window_start
    END,
    hit_count = CASE
      WHEN log.rate_limits.window_start + v_win <= v_now THEN 1
      ELSE log.rate_limits.hit_count + 1
    END
  RETURNING * INTO v_row;

  -- Opportunistically prune stale entries.
  IF (v_row.hit_count % 50) = 1 THEN
    DELETE FROM log.rate_limits WHERE window_start < v_now - interval '24 hours';
  END IF;

  IF v_row.hit_count > v_limit THEN
    v_retry := GREATEST(1, CEIL(EXTRACT(EPOCH FROM ((v_row.window_start + v_win) - v_now)))::integer);
    RETURN jsonb_build_object('allowed', false, 'remaining', 0, 'retry_after', v_retry);
  END IF;

  RETURN jsonb_build_object(
    'allowed', true,
    'remaining', GREATEST(0, v_limit - v_row.hit_count),
    'retry_after', 0
  );
END;
$$;

REVOKE ALL ON FUNCTION public.log_rate_limit_check(text, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_rate_limit_check(text, integer, integer) TO service_role;

-- ---------------------------------------------------------------------------
-- 6. Dashboard payload: strict user_id scoping on ml_predictions + photo ETag sig
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.log_dashboard_payload()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
  WITH u AS MATERIALIZED (SELECT log.current_user_id() AS id, log.current_tz() AS tz)
  SELECT jsonb_build_object(
    'as_of', now(),
    'user_id', (SELECT id FROM u),
    'meals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.eaten_at) FROM (
      SELECT id, eaten_at, meal_type, item, quantity, calories, protein_g, carbs_g, fat_g, fiber_g, source, notes
      FROM log.meals WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'weights', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.measured_at) FROM (
      SELECT id, measured_at, weight_lb, notes
      FROM log.weights WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'doses', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.taken_at) FROM (
      SELECT id, taken_at, compound, dose_mg, units, site, skipped, notes
      FROM log.doses WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'daily_totals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.date) FROM (
      SELECT date, calories, protein_g, carbs_g, fat_g, fiber_g, meal_count FROM log.daily_totals) t), '[]'::jsonb),
    'weekly_summary', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.week) FROM (
      SELECT week, avg_daily_calories, avg_protein_g, calories, days_logged, min_weight_lb, max_weight_lb, avg_weight_lb
      FROM log.weekly_summary) t), '[]'::jsonb),
    'daily_health', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.day) FROM (
      SELECT day, steps, distance_mi, active_kcal, exercise_min, stand_hours, resting_hr, hrv_ms, vo2max, sleep_hours, source
      FROM log.daily_health
      WHERE user_id = (SELECT id FROM u) AND day >= ((now() AT TIME ZONE (SELECT tz FROM u))::date - 365)) t), '[]'::jsonb),
    'health_metrics', COALESCE((SELECT jsonb_object_agg(t.metric, t.pts) FROM (
      SELECT metric, jsonb_agg(jsonb_build_array(day, value) ORDER BY day) AS pts
      FROM log.health_metrics
      WHERE user_id = (SELECT id FROM u) AND day >= ((now() AT TIME ZONE (SELECT tz FROM u))::date - 120)
      GROUP BY metric) t), '{}'::jsonb),
    'workouts', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.started_at DESC) FROM (
      SELECT id, started_at, ended_at, activity, duration_min, distance_mi, active_kcal, avg_hr, max_hr, indoor, source
      FROM log.workouts WHERE user_id = (SELECT id FROM u) ORDER BY started_at DESC LIMIT 25) t), '[]'::jsonb),
    'workout_count', (SELECT count(*)::int FROM log.workouts WHERE user_id = (SELECT id FROM u)),
    'run_weeks', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.week) FROM (
      SELECT date_trunc('week', started_at AT TIME ZONE (SELECT tz FROM u))::date AS week,
             count(*)::int AS runs,
             round(COALESCE(sum(distance_mi), 0)::numeric, 2) AS miles,
             round(COALESCE(max(distance_mi), 0)::numeric, 2) AS longest_mi,
             round(COALESCE(sum(duration_min), 0)::numeric, 0) AS minutes
      FROM log.workouts
      WHERE user_id = (SELECT id FROM u) AND activity = 'running' AND started_at >= now() - interval '26 weeks'
      GROUP BY 1) t), '[]'::jsonb),
    'health_span', (SELECT jsonb_build_object('first_day', min(day), 'last_day', max(day), 'days', count(*)::int)
      FROM log.daily_health WHERE user_id = (SELECT id FROM u)),
    'checkins', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.day) FROM (
      SELECT day, ate_vs_usual, moved_vs_usual, dose_feel, mood, food_noise, energy, sleep_quality, sleep_hours, exercise_minutes, steps, resting_hr, active_calories, earned, notes, source
      FROM log.checkins WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'side_effects', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.recorded_at) FROM (
      SELECT id, recorded_on, recorded_at, effect, severity, notes
      FROM log.side_effects WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'food_thoughts', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.thought_at) FROM (
      SELECT id, thought_at, strength, note FROM log.food_thoughts
      WHERE user_id = (SELECT id FROM u) AND thought_at >= now() - interval '180 days') t), '[]'::jsonb),
    'protocol', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.started_on NULLS LAST) FROM (
      SELECT id, compound, display_name, typical_dose_mg, units, frequency, status, half_life_hours, started_on, next_site, notes
      FROM log.protocol WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'dose_plan', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.planned_on) FROM (
      SELECT planned_on, week, compound, dose_mg, units, vial_draw, notes
      FROM log.dose_plan WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'vials', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.started_on NULLS LAST) FROM (
      SELECT id, compound, label, started_on, opened_at, total_mg, remaining_mg, total_units, remaining_units, concentration_mg_per_ml, expired_on, notes
      FROM log.vials WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'measurements', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.measured_at) FROM (
      SELECT id, measured_at, metric, value, unit, notes
      FROM log.measurements WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'profile', (SELECT to_jsonb(t) FROM (
      SELECT start_weight_lb, goal_weight_lb, height_in, notes, time_zone, display_name, settings, onboarded_at
      FROM log.profile WHERE user_id = (SELECT id FROM u)) t),
    'regimens', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.start_on) FROM (
      SELECT id, compound, display_name, dose_mg, units, every_days, days_on, days_off, time_of_day, start_on, end_on,
             concentration_mg_per_ml, sites, status, notes
      FROM log.regimen WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'goals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.due_on NULLS LAST) FROM (
      SELECT id, kind, target, unit, due_on, notes, status
      FROM log.goals WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'ml_prediction', (SELECT to_jsonb(t) FROM (
      SELECT day, sleep_crash_prob, sleep_crash_level, predicted_hrv_ms, hrv_baseline_28d,
             predicted_weight_delta_7d, drivers, patterns, model_metrics, generated_at
      FROM log.ml_predictions
      WHERE user_id = (SELECT id FROM u)
      ORDER BY day DESC LIMIT 1) t),
    'progress_photos_sig', (SELECT jsonb_build_object(
      'count', count(*)::int,
      'latest_created', max(created_at),
      'latest_taken', max(taken_at),
      'ids', COALESCE(string_agg(id::text, ',' ORDER BY id), '')
    ) FROM log.progress_photos WHERE user_id = (SELECT id FROM u))
  );
$function$;

-- ---------------------------------------------------------------------------
-- 7. Reconcile & optimize log_health_meals_sync_for and log_office_visits_for
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.log_health_meals_sync_for(p_user uuid, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_user uuid;
  v_tz text;
  v_from date;
  v_to date;
  v_from_ts timestamptz;
  v_to_ts timestamptz;
  v_mfp_days date[];
  v_row jsonb;
  v_at timestamptz;
  v_day date;
  v_day_start timestamptz;
  v_day_end timestamptz;
  v_name text;
  v_type text;
  v_app text;
  v_deleted integer := 0;
  v_n integer := 0;
BEGIN
  PERFORM public.log_as(p_user);
  v_user := log.current_user_id();
  v_tz := log.current_tz();
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_user');
  END IF;
  BEGIN
    v_from := (p_payload->>'from')::date;
    v_to := (p_payload->>'to')::date;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'from');
  END;
  IF v_from IS NULL OR v_to IS NULL OR v_to < v_from OR v_to - v_from > 31
     OR v_to > (now() AT TIME ZONE v_tz)::date + 1 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_window', 'field', 'from');
  END IF;
  IF jsonb_typeof(p_payload->'meals') IS DISTINCT FROM 'array' OR jsonb_array_length(p_payload->'meals') > 400 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_list', 'field', 'meals');
  END IF;

  -- Sargable timestamp window for meals_user_eaten_at_idx.
  v_from_ts := (v_from::timestamp AT TIME ZONE v_tz);
  v_to_ts := ((v_to + 1)::timestamp AT TIME ZONE v_tz);

  DELETE FROM log.meals
  WHERE user_id = v_user
    AND source = 'apple_health'
    AND eaten_at >= v_from_ts
    AND eaten_at < v_to_ts;
  GET DIAGNOSTICS v_deleted = ROW_COUNT;

  -- Hoist MyFitnessPal diary days once for the whole window instead of per-meal EXISTS.
  SELECT COALESCE(array_agg(DISTINCT (m.eaten_at AT TIME ZONE v_tz)::date), ARRAY[]::date[])
  INTO v_mfp_days
  FROM log.meals m
  WHERE m.user_id = v_user
    AND m.source = 'myfitnesspal'
    AND m.eaten_at >= v_from_ts
    AND m.eaten_at < v_to_ts;

  FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'meals') LOOP
    BEGIN
      v_at := (v_row->>'eaten_at')::timestamptz;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'invalid eaten_at' USING ERRCODE = 'invalid_text_representation';
    END;
    v_day := (v_at AT TIME ZONE v_tz)::date;
    IF v_at IS NULL OR v_day NOT BETWEEN v_from AND v_to THEN
      RAISE EXCEPTION 'meal outside window' USING ERRCODE = 'check_violation';
    END IF;
    v_name := NULLIF(left(trim(COALESCE(v_row->>'meal', '')), 60), '');
    v_app := NULLIF(left(trim(COALESCE(v_row->>'source_app', '')), 60), '');
    v_type := CASE lower(COALESCE(v_name, ''))
      WHEN 'breakfast' THEN 'breakfast' WHEN 'lunch' THEN 'lunch' WHEN 'dinner' THEN 'dinner'
      WHEN 'snack' THEN 'snack' WHEN 'snacks' THEN 'snack' ELSE NULL END;

    IF v_day = ANY (v_mfp_days) THEN
      IF v_type IS NOT NULL THEN
        v_day_start := (v_day::timestamp AT TIME ZONE v_tz);
        v_day_end := ((v_day + 1)::timestamp AT TIME ZONE v_tz);
        UPDATE log.meals m SET eaten_at = v_at
        WHERE m.user_id = v_user
          AND m.source = 'myfitnesspal'
          AND m.meal_type = v_type
          AND m.eaten_at >= v_day_start
          AND m.eaten_at < v_day_end;
      END IF;
      CONTINUE;
    END IF;

    INSERT INTO log.meals (eaten_at, meal_type, item, calories, protein_g, carbs_g, fat_g, fiber_g, source, notes, logged_by)
    VALUES (
      v_at, v_type,
      COALESCE(v_name, 'Food') || COALESCE(' (' || v_app || ')', ''),
      LEAST(GREATEST(NULLIF(v_row->>'calories', '')::numeric, 0), 20000),
      LEAST(GREATEST(NULLIF(v_row->>'protein_g', '')::numeric, 0), 2000),
      LEAST(GREATEST(NULLIF(v_row->>'carbs_g', '')::numeric, 0), 2000),
      LEAST(GREATEST(NULLIF(v_row->>'fat_g', '')::numeric, 0), 2000),
      LEAST(GREATEST(NULLIF(v_row->>'fiber_g', '')::numeric, 0), 2000),
      'apple_health',
      'From ' || COALESCE(v_app, 'a food app') || ' via Apple Health',
      'healthkit'
    );
    v_n := v_n + 1;
  END LOOP;

  RETURN jsonb_build_object('ok', true, 'action', 'health_meals', 'deleted', v_deleted, 'meals', v_n);
EXCEPTION
  WHEN check_violation OR invalid_text_representation OR numeric_value_out_of_range OR datetime_field_overflow OR not_null_violation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed');
END $function$;

CREATE OR REPLACE FUNCTION public.log_office_visits_for(p_user uuid, p_days integer DEFAULT 56)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_owner uuid;
  v_since timestamptz := now() - make_interval(days => GREATEST(1, LEAST(COALESCE(p_days, 56), 400)));
BEGIN
  SELECT o.user_id INTO v_owner FROM log.owner o WHERE o.singleton;
  IF p_user IS NOT NULL AND p_user IS DISTINCT FROM v_owner THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object(
    'now', now(),
    'visits', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', v.id, 'arrived_at', v.arrived_at, 'left_at', v.left_at, 'minutes', v.minutes)
             ORDER BY v.arrived_at DESC)
      FROM log.office_visits v
      WHERE v.arrived_at >= v_since OR v.left_at IS NULL
    ), '[]'::jsonb),
    'home_visits', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', h.id, 'arrived_at', h.arrived_at, 'left_at', h.left_at, 'minutes', h.minutes)
             ORDER BY h.arrived_at DESC)
      FROM log.home_visits h
      WHERE h.arrived_at >= v_since OR h.left_at IS NULL
    ), '[]'::jsonb),
    'gym_visits', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', g.id, 'arrived_at', g.arrived_at, 'left_at', g.left_at, 'minutes', g.minutes)
             ORDER BY g.arrived_at DESC)
      FROM log.gym_visits g
      WHERE g.arrived_at >= v_since OR g.left_at IS NULL
    ), '[]'::jsonb)
  );
END $function$;

-- ---------------------------------------------------------------------------
-- 8. Lock-free read path in log_claim_owner
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.log_claim_owner(p_user uuid, p_email text, p_by_passcode boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  o log.owner%ROWTYPE;
  t text;
  n bigint := 0;
  c bigint;
  taken boolean;
BEGIN
  IF NOT COALESCE(p_by_passcode, false) THEN
    SELECT * INTO o FROM log.owner WHERE singleton;
    IF o.claimed_at IS NOT NULL THEN
      RETURN jsonb_build_object('ok', true, 'owner', o.user_id = p_user, 'claimed', false);
    END IF;
    RETURN jsonb_build_object('ok', true, 'owner', false, 'claimed', false);
  END IF;

  SELECT * INTO o FROM log.owner WHERE singleton FOR UPDATE;
  IF o.claimed_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'owner', o.user_id = p_user, 'claimed', false);
  END IF;

  FOR t IN
    SELECT c2.relname FROM pg_class c2 JOIN pg_namespace n2 ON n2.oid = c2.relnamespace
    WHERE n2.nspname = 'log' AND c2.relkind = 'r' AND c2.relname <> 'owner'
      AND EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = c2.oid AND a.attname = 'user_id' AND NOT a.attisdropped
      )
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM log.%I WHERE user_id = $1)', t) INTO taken USING p_user;
    IF taken THEN
      RETURN jsonb_build_object('ok', false, 'error', 'account_has_data');
    END IF;
  END LOOP;

  FOR t IN
    SELECT c2.relname FROM pg_class c2 JOIN pg_namespace n2 ON n2.oid = c2.relnamespace
    WHERE n2.nspname = 'log' AND c2.relkind = 'r' AND c2.relname <> 'owner'
      AND EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = c2.oid AND a.attname = 'user_id' AND NOT a.attisdropped
      )
  LOOP
    EXECUTE format('UPDATE log.%I SET user_id = $1 WHERE user_id = $2', t) USING p_user, o.user_id;
    GET DIAGNOSTICS c = ROW_COUNT;
    n := n + c;
  END LOOP;

  UPDATE log.owner SET user_id = p_user, claimed_at = now() WHERE singleton;
  RETURN jsonb_build_object('ok', true, 'owner', true, 'claimed', true, 'rows', n);
END $function$;

-- ---------------------------------------------------------------------------
-- 9. Progress photo user-scoped path enforcement & lookup-before-delete helper
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.log_resolve_user_id(p_user uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
BEGIN
  PERFORM public.log_as(p_user);
  RETURN log.current_user_id();
END $function$;

REVOKE ALL ON FUNCTION public.log_resolve_user_id(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_resolve_user_id(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.log_progress_photo_lookup_for(p_user uuid, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_id uuid;
  v_path text;
BEGIN
  PERFORM public.log_as(p_user);
  IF p_payload IS NULL OR COALESCE(p_payload->>'id', '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'id');
  END IF;
  v_id := (p_payload->>'id')::uuid;
  SELECT storage_path INTO v_path
  FROM log.progress_photos
  WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', true, 'found', false, 'id', v_id);
  END IF;
  RETURN jsonb_build_object('ok', true, 'found', true, 'id', v_id, 'storage_path', v_path);
EXCEPTION
  WHEN invalid_text_representation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
END $function$;

REVOKE ALL ON FUNCTION public.log_progress_photo_lookup_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_progress_photo_lookup_for(uuid, jsonb) TO service_role;

CREATE OR REPLACE FUNCTION public.log_progress_photo_save(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_user uuid := log.current_user_id();
  v_path text;
  v_id uuid;
  v_weight_id uuid;
  v_at timestamptz;
  v_day date;
  v_lb numeric;
  v_bytes integer;
  v_notes text;
  v_is_scoped boolean;
  v_is_legacy boolean;
BEGIN
  IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_json');
  END IF;

  v_path := p_payload->>'path';
  v_is_scoped := v_path IS NOT NULL
    AND v_path ~ ('^' || v_user::text || '/[0-9]{4}/[0-9]{2}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$');
  v_is_legacy := v_path IS NOT NULL
    AND v_path ~ '^[0-9]{4}/[0-9]{2}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$'
    AND EXISTS (
      SELECT 1 FROM log.progress_photos p
      WHERE p.storage_path = v_path AND p.user_id = v_user
    );

  IF NOT v_is_scoped AND NOT v_is_legacy THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_path', 'field', 'path');
  END IF;

  IF COALESCE(p_payload->>'weight_lb', '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'weight_lb');
  END IF;
  v_lb := (p_payload->>'weight_lb')::numeric;
  IF v_lb < 50 OR v_lb > 600 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'weight_lb');
  END IF;

  IF COALESCE(p_payload->>'weight_id', '') <> '' THEN
    v_weight_id := (p_payload->>'weight_id')::uuid;
    IF NOT EXISTS (SELECT 1 FROM log.weights w WHERE w.id = v_weight_id AND w.user_id = v_user) THEN
      v_weight_id := NULL;
    END IF;
  END IF;

  IF COALESCE(p_payload->>'taken_at', '') <> '' THEN
    v_at := (p_payload->>'taken_at')::timestamptz;
  ELSE
    v_at := now();
  END IF;

  IF COALESCE(p_payload->>'day', '') <> '' THEN
    v_day := (p_payload->>'day')::date;
  ELSE
    v_day := (v_at AT TIME ZONE log.current_tz())::date;
  END IF;

  IF COALESCE(p_payload->>'byte_size', '') <> '' THEN
    v_bytes := (p_payload->>'byte_size')::integer;
    IF v_bytes < 1 OR v_bytes > 2097152 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'byte_size');
    END IF;
  END IF;

  v_notes := NULLIF(left(COALESCE(p_payload->>'notes', ''), 500), '');

  INSERT INTO log.progress_photos (
    taken_at, day, weight_lb, weight_id, storage_path, content_type, byte_size, notes, logged_by
  )
  VALUES (v_at, v_day, v_lb, v_weight_id, v_path, 'image/jpeg', v_bytes, v_notes, 'log-app')
  ON CONFLICT (storage_path) DO UPDATE SET
    taken_at = EXCLUDED.taken_at,
    day = EXCLUDED.day,
    weight_lb = EXCLUDED.weight_lb,
    weight_id = EXCLUDED.weight_id,
    byte_size = EXCLUDED.byte_size,
    notes = COALESCE(EXCLUDED.notes, log.progress_photos.notes),
    content_type = 'image/jpeg'
  WHERE log.progress_photos.user_id = v_user
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_path', 'field', 'path');
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'action', 'progress_photo_save',
    'id', v_id,
    'path', v_path,
    'weight_lb', v_lb,
    'weight_id', v_weight_id,
    'taken_at', v_at,
    'day', v_day
  );
EXCEPTION
  WHEN invalid_text_representation OR numeric_value_out_of_range OR datetime_field_overflow THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed');
END;
$function$;

-- ---------------------------------------------------------------------------
-- 10. Hardened RPC validation & safety (settings cap, NULLIF macros, guards)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.log_account_setup_for(p_user uuid, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_tz text := NULLIF(p_payload->>'time_zone', '');
  v_user uuid;
  v_current_settings jsonb;
  v_next_settings jsonb;
BEGIN
  PERFORM public.log_as(p_user);
  v_user := log.current_user_id();
  IF v_tz IS NOT NULL AND NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = v_tz) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_time_zone', 'field', 'time_zone');
  END IF;
  INSERT INTO log.profile (user_id) VALUES (v_user) ON CONFLICT (user_id) DO NOTHING;

  SELECT COALESCE(settings, '{}'::jsonb) INTO v_current_settings
  FROM log.profile WHERE user_id = v_user;

  IF jsonb_typeof(p_payload->'settings') = 'object' THEN
    v_next_settings := v_current_settings || (p_payload->'settings');
    IF octet_length(v_next_settings::text) > 16384 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'settings_too_large', 'field', 'settings');
    END IF;
  ELSE
    v_next_settings := v_current_settings;
  END IF;

  UPDATE log.profile SET
    display_name = COALESCE(NULLIF(left(p_payload->>'display_name', 80), ''), display_name),
    time_zone = COALESCE(v_tz, time_zone),
    start_weight_lb = COALESCE(NULLIF(p_payload->>'start_weight_lb', '')::numeric, start_weight_lb),
    goal_weight_lb = COALESCE(NULLIF(p_payload->>'goal_weight_lb', '')::numeric, goal_weight_lb),
    height_in = COALESCE(NULLIF(p_payload->>'height_in', '')::numeric, height_in),
    settings = v_next_settings,
    onboarded_at = CASE WHEN (p_payload->>'done')::boolean IS TRUE THEN COALESCE(onboarded_at, now()) ELSE onboarded_at END,
    updated_at = now()
  WHERE user_id = v_user;
  RETURN jsonb_build_object('ok', true, 'action', 'account_setup');
EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
  RETURN jsonb_build_object('ok', false, 'error', 'validation_failed');
END $function$;

CREATE OR REPLACE FUNCTION public.log_meal_for(p_user uuid, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_items jsonb := p_payload->'items';
  v_type text := NULLIF(p_payload->>'meal_type', '');
  v_at timestamptz := COALESCE(NULLIF(p_payload->>'eaten_at', '')::timestamptz, now());
  v_source text := COALESCE(NULLIF(p_payload->>'source', ''), 'app');
  v_note text := NULLIF(left(p_payload->>'notes', 500), '');
  it jsonb; v_ids uuid[] := '{}'; v_id uuid; v_kcal numeric := 0; v_user uuid;
  v_cal numeric; v_pro numeric; v_carb numeric; v_fat numeric; v_fib numeric;
BEGIN
  PERFORM public.log_as(p_user);
  v_user := log.current_user_id();
  IF jsonb_typeof(v_items) <> 'array' OR jsonb_array_length(v_items) NOT BETWEEN 1 AND 30 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed', 'field', 'items');
  END IF;
  IF v_type IS NOT NULL AND v_type NOT IN ('breakfast', 'lunch', 'dinner', 'snack') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed', 'field', 'meal_type');
  END IF;
  IF v_at > now() + interval '1 hour' OR v_at < now() - interval '7 days' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed', 'field', 'eaten_at');
  END IF;
  IF v_source NOT IN ('app', 'app-ai') THEN v_source := 'app'; END IF;
  FOR it IN SELECT * FROM jsonb_array_elements(v_items) LOOP
    v_cal := NULLIF(it->>'calories', '')::numeric;
    v_pro := NULLIF(it->>'protein_g', '')::numeric;
    v_carb := NULLIF(it->>'carbs_g', '')::numeric;
    v_fat := NULLIF(it->>'fat_g', '')::numeric;
    v_fib := NULLIF(it->>'fiber_g', '')::numeric;
    IF NULLIF(btrim(it->>'item'), '') IS NULL OR length(it->>'item') > 200
       OR COALESCE(v_cal, 0) NOT BETWEEN 0 AND 5000
       OR COALESCE(v_pro, 0) NOT BETWEEN 0 AND 500
       OR COALESCE(v_carb, 0) NOT BETWEEN 0 AND 1000
       OR COALESCE(v_fat, 0) NOT BETWEEN 0 AND 500
       OR COALESCE(v_fib, 0) NOT BETWEEN 0 AND 200 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'validation_failed', 'field', 'items');
    END IF;
  END LOOP;
  FOR it IN SELECT * FROM jsonb_array_elements(v_items) LOOP
    v_cal := NULLIF(it->>'calories', '')::numeric;
    v_pro := NULLIF(it->>'protein_g', '')::numeric;
    v_carb := NULLIF(it->>'carbs_g', '')::numeric;
    v_fat := NULLIF(it->>'fat_g', '')::numeric;
    v_fib := NULLIF(it->>'fiber_g', '')::numeric;
    INSERT INTO log.meals (user_id, eaten_at, meal_type, item, quantity, calories, protein_g, carbs_g, fat_g, fiber_g, source, notes, logged_by)
    VALUES (v_user, v_at, v_type, btrim(it->>'item'), NULLIF(left(it->>'quantity', 100), ''),
            v_cal, v_pro, v_carb, v_fat, v_fib, v_source, v_note, 'app')
    RETURNING id INTO v_id;
    v_ids := v_ids || v_id;
    v_kcal := v_kcal + COALESCE(v_cal, 0);
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'action', 'meal_log', 'ids', to_jsonb(v_ids), 'calories', v_kcal);
EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range OR invalid_datetime_format OR datetime_field_overflow THEN
  RETURN jsonb_build_object('ok', false, 'error', 'validation_failed');
END $function$;

CREATE OR REPLACE FUNCTION public.log_dose_update(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_id uuid;
  v_compound text;
  v_sites text[] := ARRAY['Abd LR','Abd LL','Abd UR','Abd UL','Love L','Love R'];
  v_bool boolean;
  v_num numeric;
  v_units numeric;
  v_site text;
  v_at timestamptz;
  v_constraint text;
BEGIN
  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
  IF v_compound !~ '^[a-z0-9][a-z0-9_-]{1,39}$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
  END IF;

  BEGIN
    v_bool := COALESCE(NULLIF(p_payload->>'skipped', '')::boolean, false);
  EXCEPTION WHEN invalid_text_representation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'skipped');
  END;

  v_num := NULL;
  IF COALESCE(p_payload->>'dose_mg','') <> '' THEN
    BEGIN
      v_num := (p_payload->>'dose_mg')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'dose_mg');
    END;
    IF v_num < 0.05 OR v_num > 50 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'dose_mg');
    END IF;
  ELSIF NOT v_bool THEN
    RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'dose_mg');
  END IF;

  v_units := NULL;
  IF COALESCE(p_payload->>'units','') <> '' THEN
    BEGIN
      v_units := (p_payload->>'units')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'units');
    END;
    IF v_units < 0 OR v_units > 1000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'units');
    END IF;
  END IF;

  v_site := NULLIF(trim(p_payload->>'site'), '');
  IF v_site IS NOT NULL AND NOT (v_site = ANY (v_sites)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'site');
  END IF;

  IF COALESCE(p_payload->>'taken_at','') <> '' THEN
    BEGIN
      v_at := (p_payload->>'taken_at')::timestamptz;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'taken_at');
    END;
    IF v_at > now() THEN
      RETURN jsonb_build_object('ok', false, 'error', 'in_future', 'field', 'taken_at');
    END IF;
  END IF;

  BEGIN
    UPDATE log.doses SET
      compound = v_compound,
      dose_mg = v_num,
      units = v_units,
      site = v_site,
      skipped = v_bool,
      notes = NULLIF(left(p_payload->>'notes', 2000), ''),
      taken_at = COALESCE(v_at, taken_at)
    WHERE id = v_id AND user_id = log.current_user_id();
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
    IF v_constraint = 'doses_compound_check' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
    END IF;
    RAISE;
  END;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'dose_update', 'id', v_id, 'compound', v_compound,
                            'skipped', v_bool, 'site', v_site, 'dose_mg', v_num);
END $function$;

CREATE OR REPLACE FUNCTION public.log_vial_update_for(p_user uuid, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_id uuid;
  v_compound text;
  v_mg numeric;
  v_rem_mg numeric;
  v_units numeric;
  v_rem_units numeric;
  v_conc numeric;
  v_day date;
  v_has_opened boolean := p_payload ? 'opened';
  v_opened boolean;
BEGIN
  PERFORM public.log_as(p_user);

  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
  IF v_compound <> ALL (public.log_compounds()) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
  END IF;

  IF v_has_opened THEN
    BEGIN
      v_opened := COALESCE(NULLIF(p_payload->>'opened', '')::boolean, false);
    EXCEPTION WHEN invalid_text_representation THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'opened');
    END;
  END IF;

  IF COALESCE(p_payload->>'total_mg','') <> '' THEN
    BEGIN
      v_mg := (p_payload->>'total_mg')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'total_mg');
    END;
    IF v_mg <= 0 OR v_mg > 10000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_mg');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'remaining_mg','') <> '' THEN
    BEGIN
      v_rem_mg := (p_payload->>'remaining_mg')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'remaining_mg');
    END;
    IF v_rem_mg < 0 OR v_rem_mg > 10000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'remaining_mg');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'total_units','') <> '' THEN
    BEGIN
      v_units := (p_payload->>'total_units')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'total_units');
    END;
    IF v_units <= 0 OR v_units > 100000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_units');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'remaining_units','') <> '' THEN
    BEGIN
      v_rem_units := (p_payload->>'remaining_units')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'remaining_units');
    END;
    IF v_rem_units < 0 OR v_rem_units > 100000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'remaining_units');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'concentration_mg_per_ml','') <> '' THEN
    BEGIN
      v_conc := (p_payload->>'concentration_mg_per_ml')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'concentration_mg_per_ml');
    END;
    IF v_conc <= 0 OR v_conc > 1000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'concentration_mg_per_ml');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'expired_on','') <> '' THEN
    BEGIN
      v_day := (p_payload->>'expired_on')::date;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'expired_on');
    END;
  END IF;

  UPDATE log.vials SET
    compound = v_compound,
    label = NULLIF(left(p_payload->>'label', 80), ''),
    total_mg = v_mg,
    remaining_mg = v_rem_mg,
    total_units = v_units,
    remaining_units = v_rem_units,
    concentration_mg_per_ml = v_conc,
    expired_on = v_day,
    notes = NULLIF(left(p_payload->>'notes', 2000), ''),
    opened_at = CASE WHEN v_has_opened
      THEN CASE WHEN v_opened THEN COALESCE(opened_at, now()) ELSE NULL END
      ELSE opened_at END,
    started_on = CASE WHEN v_has_opened
      THEN CASE WHEN v_opened
        THEN COALESCE(started_on, (now() AT TIME ZONE log.current_tz())::date) ELSE NULL END
      ELSE started_on END
  WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'vial_update', 'id', v_id, 'compound', v_compound);
END $function$;

CREATE OR REPLACE FUNCTION public.log_workout_log_for(p_user uuid, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_id uuid;
  v_user uuid;
  v_activity text;
  v_duration numeric;
  v_kcal integer;
  v_indoor boolean;
  v_at timestamptz;
  v_end timestamptz;
BEGIN
  PERFORM public.log_as(p_user);
  v_user := log.current_user_id();

  v_activity := btrim(COALESCE(p_payload->>'activity', 'Strength training'));
  IF v_activity = '' OR length(v_activity) > 80 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_activity', 'field', 'activity');
  END IF;

  IF COALESCE(p_payload->>'duration_min', '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'duration_min');
  END IF;
  BEGIN
    v_duration := (p_payload->>'duration_min')::numeric;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'duration_min');
  END;
  IF v_duration < 1 OR v_duration > 600 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'duration_min');
  END IF;

  IF COALESCE(p_payload->>'active_kcal', '') <> '' THEN
    BEGIN
      v_kcal := round((p_payload->>'active_kcal')::numeric)::integer;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'active_kcal');
    END;
    IF v_kcal < 0 OR v_kcal > 5000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'active_kcal');
    END IF;
  END IF;

  BEGIN
    v_indoor := COALESCE(NULLIF(p_payload->>'indoor', '')::boolean, true);
  EXCEPTION WHEN invalid_text_representation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'indoor');
  END;

  IF COALESCE(p_payload->>'started_at', '') <> '' THEN
    BEGIN
      v_at := (p_payload->>'started_at')::timestamptz;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'started_at');
    END;
    IF v_at > now() + interval '5 minutes' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'in_future', 'field', 'started_at');
    END IF;
  ELSE
    v_at := now() - make_interval(mins => round(v_duration)::int);
  END IF;

  v_end := v_at + make_interval(secs => round(v_duration * 60)::int);

  INSERT INTO log.workouts (user_id, started_at, ended_at, activity, duration_min, active_kcal, indoor, source)
  VALUES (
    v_user,
    v_at,
    v_end,
    v_activity,
    round(v_duration, 1),
    v_kcal,
    v_indoor,
    'manual'
  )
  ON CONFLICT (user_id, started_at, activity, source) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'duplicate', 'field', 'started_at');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'workout_log', 'id', v_id, 'activity', v_activity, 'duration_min', round(v_duration, 1));
END $function$;

CREATE OR REPLACE FUNCTION public.log_write(p_action text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_today date := (now() AT TIME ZONE log.current_tz())::date;
  v_day date;
  v_id uuid;
  v_at timestamptz;
  v_text text;
  v_num numeric;
  v_int integer;
  v_bool boolean;
  v_compound text;
  v_site text;
  v_next text;
  v_effect text;
  v_unit text;
  v_metric text;
  v_idx integer;
  v_sites constant text[] := ARRAY['Abd LR','Abd LL','Abd UR','Abd UL','Love L','Love R'];
  v_row jsonb;
  v_n1 integer := 0;
  v_n2 integer := 0;
  v_n3 integer := 0;
  v_n4 integer := 0;
  v_total_mg numeric;
  v_total_units numeric;
  v_conc numeric;
BEGIN
  IF p_action IS NULL OR p_action = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_action', 'field', 'action');
  END IF;
  IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
    p_payload := '{}'::jsonb;
  END IF;

  CASE p_action
  WHEN 'checkin_upsert' THEN
    IF p_payload ? 'day' AND COALESCE(p_payload->>'day', '') <> '' THEN
      BEGIN
        v_day := (p_payload->>'day')::date;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'day');
      END;
    ELSE
      v_day := v_today;
    END IF;
    IF v_day < DATE '2020-01-01' OR v_day > v_today + 7 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'date_out_of_range', 'field', 'day');
    END IF;

    IF p_payload ? 'ate_vs_usual' AND COALESCE(p_payload->>'ate_vs_usual','') <> ''
       AND (p_payload->>'ate_vs_usual') NOT IN ('less','usual','more') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'ate_vs_usual');
    END IF;
    IF p_payload ? 'moved_vs_usual' AND COALESCE(p_payload->>'moved_vs_usual','') <> ''
       AND (p_payload->>'moved_vs_usual') NOT IN ('less','usual','more') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'moved_vs_usual');
    END IF;
    IF p_payload ? 'dose_feel' AND COALESCE(p_payload->>'dose_feel','') <> ''
       AND (p_payload->>'dose_feel') NOT IN ('strong','fading','not_feeling_it') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'dose_feel');
    END IF;

    INSERT INTO log.checkins (
      day, ate_vs_usual, moved_vs_usual, dose_feel,
      mood, food_noise, energy, sleep_quality,
      sleep_hours, exercise_minutes, steps, resting_hr, active_calories,
      earned, notes, source, logged_by, checked_in_at
    )
    VALUES (
      v_day,
      NULLIF(p_payload->>'ate_vs_usual',''),
      NULLIF(p_payload->>'moved_vs_usual',''),
      NULLIF(p_payload->>'dose_feel',''),
      CASE WHEN p_payload ? 'mood' AND COALESCE(p_payload->>'mood','') <> '' THEN (p_payload->>'mood')::integer END,
      CASE WHEN p_payload ? 'food_noise' AND COALESCE(p_payload->>'food_noise','') <> '' THEN (p_payload->>'food_noise')::integer END,
      CASE WHEN p_payload ? 'energy' AND COALESCE(p_payload->>'energy','') <> '' THEN (p_payload->>'energy')::integer END,
      CASE WHEN p_payload ? 'sleep_quality' AND COALESCE(p_payload->>'sleep_quality','') <> '' THEN (p_payload->>'sleep_quality')::integer END,
      CASE WHEN p_payload ? 'sleep_hours' AND COALESCE(p_payload->>'sleep_hours','') <> '' THEN (p_payload->>'sleep_hours')::numeric END,
      CASE WHEN p_payload ? 'exercise_minutes' AND COALESCE(p_payload->>'exercise_minutes','') <> '' THEN (p_payload->>'exercise_minutes')::integer END,
      CASE WHEN p_payload ? 'steps' AND COALESCE(p_payload->>'steps','') <> '' THEN (p_payload->>'steps')::integer END,
      CASE WHEN p_payload ? 'resting_hr' AND COALESCE(p_payload->>'resting_hr','') <> '' THEN (p_payload->>'resting_hr')::integer END,
      CASE WHEN p_payload ? 'active_calories' AND COALESCE(p_payload->>'active_calories','') <> '' THEN (p_payload->>'active_calories')::integer END,
      CASE WHEN p_payload ? 'earned' THEN (p_payload->>'earned')::boolean END,
      NULLIF(left(p_payload->>'notes', 2000), ''),
      COALESCE(NULLIF(p_payload->>'source',''), 'log-app'),
      'log-app',
      now()
    )
    ON CONFLICT (user_id, day) DO UPDATE SET
      ate_vs_usual = COALESCE(EXCLUDED.ate_vs_usual, log.checkins.ate_vs_usual),
      moved_vs_usual = COALESCE(EXCLUDED.moved_vs_usual, log.checkins.moved_vs_usual),
      dose_feel = COALESCE(EXCLUDED.dose_feel, log.checkins.dose_feel),
      mood = COALESCE(EXCLUDED.mood, log.checkins.mood),
      food_noise = COALESCE(EXCLUDED.food_noise, log.checkins.food_noise),
      energy = COALESCE(EXCLUDED.energy, log.checkins.energy),
      sleep_quality = COALESCE(EXCLUDED.sleep_quality, log.checkins.sleep_quality),
      sleep_hours = COALESCE(EXCLUDED.sleep_hours, log.checkins.sleep_hours),
      exercise_minutes = COALESCE(EXCLUDED.exercise_minutes, log.checkins.exercise_minutes),
      steps = COALESCE(EXCLUDED.steps, log.checkins.steps),
      resting_hr = COALESCE(EXCLUDED.resting_hr, log.checkins.resting_hr),
      active_calories = COALESCE(EXCLUDED.active_calories, log.checkins.active_calories),
      earned = COALESCE(EXCLUDED.earned, log.checkins.earned),
      notes = COALESCE(EXCLUDED.notes, log.checkins.notes),
      source = COALESCE(EXCLUDED.source, log.checkins.source),
      logged_by = 'log-app',
      checked_in_at = now();

    RETURN jsonb_build_object('ok', true, 'action', 'checkin_upsert', 'day', v_day);

  WHEN 'earn_it' THEN
    IF p_payload ? 'day' AND COALESCE(p_payload->>'day', '') <> '' THEN
      BEGIN
        v_day := (p_payload->>'day')::date;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'day');
      END;
    ELSE
      v_day := v_today;
    END IF;
    IF v_day < DATE '2020-01-01' OR v_day > v_today + 7 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'date_out_of_range', 'field', 'day');
    END IF;
    IF NOT (p_payload ? 'earned') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'earned');
    END IF;
    v_bool := (p_payload->>'earned')::boolean;
    INSERT INTO log.checkins (day, earned, source, logged_by, checked_in_at)
    VALUES (v_day, v_bool, 'log-app', 'log-app', now())
    ON CONFLICT (user_id, day) DO UPDATE SET
      earned = EXCLUDED.earned,
      logged_by = 'log-app',
      checked_in_at = now();
    RETURN jsonb_build_object('ok', true, 'action', 'earn_it', 'day', v_day, 'earned', v_bool);

  WHEN 'weigh_in' THEN
    IF COALESCE(p_payload->>'weight_lb','') = '' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'weight_lb');
    END IF;
    BEGIN
      v_num := (p_payload->>'weight_lb')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'weight_lb');
    END;
    IF v_num < 50 OR v_num > 600 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'weight_lb');
    END IF;
    IF p_payload ? 'measured_at' AND COALESCE(p_payload->>'measured_at','') <> '' THEN
      BEGIN
        v_at := (p_payload->>'measured_at')::timestamptz;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'measured_at');
      END;
      IF v_at < TIMESTAMPTZ '2010-01-01T00:00:00Z' OR v_at > now() + interval '1 day' THEN
        RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'measured_at');
      END IF;
    ELSE
      v_at := now();
    END IF;
    INSERT INTO log.weights (measured_at, weight_lb, notes)
    VALUES (v_at, v_num, NULLIF(left(p_payload->>'notes', 2000), ''))
    RETURNING id INTO v_id;
    RETURN jsonb_build_object('ok', true, 'action', 'weigh_in', 'id', v_id, 'weight_lb', v_num, 'measured_at', v_at);

  WHEN 'dose_log' THEN
    v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
    IF v_compound <> ALL (public.log_compounds()) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
    END IF;
    v_bool := COALESCE(NULLIF(p_payload->>'skipped', '')::boolean, false);
    v_num := NULL;
    IF NOT v_bool THEN
      IF COALESCE(p_payload->>'dose_mg','') = '' THEN
        RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'dose_mg');
      END IF;
      BEGIN
        v_num := (p_payload->>'dose_mg')::numeric;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'dose_mg');
      END;
      IF v_num < 0.05 OR v_num > 50 THEN
        RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'dose_mg');
      END IF;
    ELSIF COALESCE(p_payload->>'dose_mg','') <> '' THEN
      BEGIN
        v_num := (p_payload->>'dose_mg')::numeric;
      EXCEPTION WHEN others THEN
        v_num := NULL;
      END;
    END IF;
    v_site := NULLIF(trim(p_payload->>'site'), '');
    IF v_site IS NOT NULL AND NOT (v_site = ANY (v_sites)) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'site');
    END IF;
    IF p_payload ? 'taken_at' AND COALESCE(p_payload->>'taken_at','') <> '' THEN
      BEGIN
        v_at := (p_payload->>'taken_at')::timestamptz;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'taken_at');
      END;
      IF v_at < TIMESTAMPTZ '2010-01-01T00:00:00Z' OR v_at > now() + interval '1 day' THEN
        RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'taken_at');
      END IF;
    ELSE
      v_at := now();
    END IF;
    INSERT INTO log.doses (taken_at, compound, dose_mg, units, notes, site, skipped)
    VALUES (
      v_at,
      v_compound,
      v_num,
      CASE WHEN COALESCE(p_payload->>'units','') <> '' THEN (p_payload->>'units')::numeric END,
      NULLIF(left(p_payload->>'notes', 2000), ''),
      v_site,
      v_bool
    )
    RETURNING id INTO v_id;
    -- Only rotate protocol.next_site if this is not a backdated dose older than an existing shot.
    IF v_site IS NOT NULL AND NOT v_bool
       AND NOT EXISTS (
         SELECT 1 FROM log.doses d
         WHERE d.user_id = log.current_user_id()
           AND d.compound = v_compound
           AND NOT COALESCE(d.skipped, false)
           AND d.taken_at > v_at
       ) THEN
      v_idx := array_position(v_sites, v_site);
      IF v_idx IS NOT NULL THEN
        v_next := v_sites[1 + (v_idx % array_length(v_sites, 1))];
        UPDATE log.protocol
        SET next_site = v_next
        WHERE user_id = log.current_user_id() AND compound = v_compound AND status IN ('active','paused');
      END IF;
    END IF;
    RETURN jsonb_build_object('ok', true, 'action', 'dose_log', 'id', v_id, 'compound', v_compound, 'skipped', v_bool, 'site', v_site, 'taken_at', v_at);

  WHEN 'side_effect_upsert' THEN
    v_effect := trim(COALESCE(p_payload->>'effect',''));
    IF v_effect = '' OR length(v_effect) > 80 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_text', 'field', 'effect');
    END IF;
    IF COALESCE(p_payload->>'severity','') = '' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'severity');
    END IF;
    BEGIN
      v_int := (p_payload->>'severity')::integer;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'severity');
    END;
    IF v_int < 1 OR v_int > 10 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'severity');
    END IF;
    IF p_payload ? 'recorded_on' AND COALESCE(p_payload->>'recorded_on','') <> '' THEN
      BEGIN
        v_day := (p_payload->>'recorded_on')::date;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'recorded_on');
      END;
    ELSE
      v_day := v_today;
    END IF;
    IF v_day < DATE '2020-01-01' OR v_day > v_today + 1 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'date_out_of_range', 'field', 'recorded_on');
    END IF;
    INSERT INTO log.side_effects (recorded_on, recorded_at, effect, severity, notes, logged_by)
    VALUES (v_day, now(), v_effect, v_int, NULLIF(left(p_payload->>'notes', 2000), ''), 'log-app')
    ON CONFLICT (user_id, recorded_on, effect) DO UPDATE SET
      severity = EXCLUDED.severity,
      notes = COALESCE(EXCLUDED.notes, log.side_effects.notes),
      recorded_at = now(),
      logged_by = 'log-app'
    RETURNING id INTO v_id;
    RETURN jsonb_build_object('ok', true, 'action', 'side_effect_upsert', 'id', v_id, 'recorded_on', v_day, 'effect', v_effect);

  WHEN 'measurement' THEN
    v_metric := lower(trim(COALESCE(p_payload->>'metric','')));
    v_metric := regexp_replace(v_metric, '[^a-z0-9 _-]', '', 'g');
    v_metric := NULLIF(left(v_metric, 40), '');
    IF v_metric IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_text', 'field', 'metric');
    END IF;
    IF COALESCE(p_payload->>'value','') = '' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'value');
    END IF;
    BEGIN
      v_num := (p_payload->>'value')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'value');
    END;
    IF v_num < 0 OR v_num > 1000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'value');
    END IF;
    v_unit := COALESCE(NULLIF(trim(p_payload->>'unit'), ''), 'in');
    IF v_unit NOT IN ('in','cm','%','lb','kg','mm') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'unit');
    END IF;
    IF p_payload ? 'measured_at' AND COALESCE(p_payload->>'measured_at','') <> '' THEN
      BEGIN
        v_at := (p_payload->>'measured_at')::timestamptz;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'measured_at');
      END;
      IF v_at < TIMESTAMPTZ '2010-01-01T00:00:00Z' OR v_at > now() + interval '1 day' THEN
        RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'measured_at');
      END IF;
    ELSE
      v_at := now();
    END IF;
    INSERT INTO log.measurements (measured_at, metric, value, unit, notes, logged_by)
    VALUES (v_at, v_metric, v_num, v_unit, NULLIF(left(p_payload->>'notes', 2000), ''), 'log-app')
    RETURNING id INTO v_id;
    RETURN jsonb_build_object('ok', true, 'action', 'measurement', 'id', v_id, 'metric', v_metric);

  WHEN 'vial_start' THEN
    v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
    IF v_compound <> ALL (public.log_compounds()) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
    END IF;
    IF COALESCE(p_payload->>'total_mg','') = '' AND COALESCE(p_payload->>'total_units','') = '' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'total_mg');
    END IF;
    v_total_mg := NULLIF(p_payload->>'total_mg', '')::numeric;
    v_total_units := NULLIF(p_payload->>'total_units', '')::numeric;
    v_conc := NULLIF(p_payload->>'concentration_mg_per_ml', '')::numeric;
    IF v_total_mg IS NOT NULL AND (v_total_mg <= 0 OR v_total_mg > 10000) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_mg');
    END IF;
    IF v_total_units IS NOT NULL AND (v_total_units <= 0 OR v_total_units > 100000) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_units');
    END IF;
    IF v_conc IS NOT NULL AND (v_conc <= 0 OR v_conc > 1000) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'concentration_mg_per_ml');
    END IF;
    IF p_payload ? 'started_on' AND COALESCE(p_payload->>'started_on','') <> '' THEN
      BEGIN
        v_day := (p_payload->>'started_on')::date;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'started_on');
      END;
    ELSE
      v_day := v_today;
    END IF;
    INSERT INTO log.vials (
      compound, label, started_on, opened_at,
      total_mg, remaining_mg, total_units, remaining_units,
      concentration_mg_per_ml, expired_on, notes, logged_by
    )
    VALUES (
      v_compound,
      NULLIF(left(trim(COALESCE(p_payload->>'label','')), 80), ''),
      v_day,
      now(),
      v_total_mg,
      CASE WHEN COALESCE(p_payload->>'remaining_mg','') <> '' THEN (p_payload->>'remaining_mg')::numeric
           ELSE v_total_mg END,
      v_total_units,
      CASE WHEN COALESCE(p_payload->>'remaining_units','') <> '' THEN (p_payload->>'remaining_units')::numeric
           ELSE v_total_units END,
      v_conc,
      CASE WHEN COALESCE(p_payload->>'expired_on','') <> '' THEN (p_payload->>'expired_on')::date END,
      NULLIF(left(p_payload->>'notes', 2000), ''),
      'log-app'
    )
    RETURNING id INTO v_id;
    RETURN jsonb_build_object('ok', true, 'action', 'vial_start', 'id', v_id, 'compound', v_compound);

  WHEN 'profile_update' THEN
    INSERT INTO log.profile (user_id) VALUES (log.current_user_id()) ON CONFLICT (user_id) DO NOTHING;
    UPDATE log.profile SET
      start_weight_lb = CASE WHEN COALESCE(p_payload->>'start_weight_lb','') <> '' THEN (p_payload->>'start_weight_lb')::numeric ELSE start_weight_lb END,
      goal_weight_lb = CASE WHEN p_payload ? 'goal_weight_lb' AND COALESCE(p_payload->>'goal_weight_lb','') <> '' THEN (p_payload->>'goal_weight_lb')::numeric
                            WHEN p_payload ? 'goal_weight_lb' AND p_payload->>'goal_weight_lb' = '' THEN NULL
                            ELSE goal_weight_lb END,
      height_in = CASE WHEN COALESCE(p_payload->>'height_in','') <> '' THEN (p_payload->>'height_in')::numeric ELSE height_in END,
      notes = COALESCE(NULLIF(left(p_payload->>'notes', 2000), ''), notes),
      updated_at = now()
    WHERE user_id = log.current_user_id();
    RETURN jsonb_build_object('ok', true, 'action', 'profile_update');

  WHEN 'goal_set' THEN
    v_text := lower(trim(COALESCE(p_payload->>'kind','')));
    IF v_text NOT IN ('calories','protein') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'kind');
    END IF;
    IF COALESCE(p_payload->>'target','') = '' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'target');
    END IF;
    BEGIN
      v_num := (p_payload->>'target')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'target');
    END;
    IF (v_text = 'calories' AND (v_num < 800 OR v_num > 6000))
       OR (v_text = 'protein' AND (v_num < 20 OR v_num > 400)) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'target');
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(log.current_user_id()::text || ':' || v_text, 503));
    v_unit := CASE v_text WHEN 'calories' THEN 'kcal' ELSE 'g' END;
    SELECT id INTO v_id FROM log.goals
    WHERE user_id = log.current_user_id() AND kind = v_text AND status = 'active' AND target = v_num
    ORDER BY created_at DESC
    LIMIT 1;
    IF v_id IS NOT NULL THEN
      RETURN jsonb_build_object('ok', true, 'action', 'goal_set', 'id', v_id, 'kind', v_text, 'target', v_num, 'unit', v_unit, 'unchanged', true);
    END IF;
    UPDATE log.goals SET status = 'retired'
    WHERE user_id = log.current_user_id() AND kind = v_text AND status = 'active';
    GET DIAGNOSTICS v_int = ROW_COUNT;
    INSERT INTO log.goals (kind, target, unit, notes, status)
    VALUES (v_text, v_num, v_unit, NULLIF(left(p_payload->>'notes', 2000), ''), 'active')
    RETURNING id INTO v_id;
    RETURN jsonb_build_object('ok', true, 'action', 'goal_set', 'id', v_id, 'kind', v_text, 'target', v_num, 'unit', v_unit, 'retired', v_int);

  WHEN 'food_thought' THEN
    IF COALESCE(p_payload->>'at','') <> '' THEN
      BEGIN
        v_at := (p_payload->>'at')::timestamptz;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'at');
      END;
      IF v_at < now() - interval '7 days' OR v_at > now() + interval '5 minutes' THEN
        RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'at');
      END IF;
    ELSE
      v_at := now();
    END IF;
    v_int := NULL;
    IF COALESCE(p_payload->>'strength','') <> '' THEN
      v_int := (p_payload->>'strength')::integer;
      IF v_int < 1 OR v_int > 3 THEN
        RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'strength');
      END IF;
    END IF;
    INSERT INTO log.food_thoughts (thought_at, strength, note, logged_by)
    VALUES (v_at, v_int, NULLIF(left(p_payload->>'note', 500), ''), 'log-app')
    RETURNING id INTO v_id;
    RETURN jsonb_build_object('ok', true, 'action', 'food_thought', 'id', v_id, 'at', v_at);

  WHEN 'health_sync' THEN
    -- Serialize per-user health_sync to prevent overlapping foreground/background duplicates.
    PERFORM pg_advisory_xact_lock(hashtextextended(log.current_user_id()::text, 502));

    IF jsonb_typeof(p_payload->'days') = 'array' THEN
      IF jsonb_array_length(p_payload->'days') > 62 THEN
        RETURN jsonb_build_object('ok', false, 'error', 'too_many', 'field', 'days');
      END IF;
      FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'days') LOOP
        BEGIN
          v_day := (v_row->>'day')::date;
        EXCEPTION WHEN others THEN
          RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'days.day');
        END;
        IF v_day < DATE '2015-01-01' OR v_day > v_today + 1 THEN
          RETURN jsonb_build_object('ok', false, 'error', 'date_out_of_range', 'field', 'days.day');
        END IF;
        INSERT INTO log.daily_health (day, steps, distance_mi, active_kcal, exercise_min, stand_hours, resting_hr, hrv_ms, vo2max, sleep_hours, source, imported_at)
        VALUES (
          v_day,
          CASE WHEN COALESCE(v_row->>'steps','') <> '' THEN round((v_row->>'steps')::numeric)::integer END,
          CASE WHEN COALESCE(v_row->>'distance_mi','') <> '' THEN round((v_row->>'distance_mi')::numeric, 2) END,
          CASE WHEN COALESCE(v_row->>'active_kcal','') <> '' THEN round((v_row->>'active_kcal')::numeric)::integer END,
          CASE WHEN COALESCE(v_row->>'exercise_min','') <> '' THEN round((v_row->>'exercise_min')::numeric)::integer END,
          CASE WHEN COALESCE(v_row->>'stand_hours','') <> '' THEN round((v_row->>'stand_hours')::numeric)::integer END,
          CASE WHEN COALESCE(v_row->>'resting_hr','') <> '' THEN round((v_row->>'resting_hr')::numeric)::integer END,
          CASE WHEN COALESCE(v_row->>'hrv_ms','') <> '' THEN round((v_row->>'hrv_ms')::numeric)::integer END,
          CASE WHEN COALESCE(v_row->>'vo2max','') <> '' THEN round((v_row->>'vo2max')::numeric, 1) END,
          CASE WHEN COALESCE(v_row->>'sleep_hours','') <> '' THEN round((v_row->>'sleep_hours')::numeric, 2) END,
          'healthkit',
          now()
        )
        ON CONFLICT (user_id, day) DO UPDATE SET
          steps = COALESCE(EXCLUDED.steps, log.daily_health.steps),
          distance_mi = COALESCE(EXCLUDED.distance_mi, log.daily_health.distance_mi),
          active_kcal = COALESCE(EXCLUDED.active_kcal, log.daily_health.active_kcal),
          exercise_min = COALESCE(EXCLUDED.exercise_min, log.daily_health.exercise_min),
          stand_hours = COALESCE(EXCLUDED.stand_hours, log.daily_health.stand_hours),
          resting_hr = COALESCE(EXCLUDED.resting_hr, log.daily_health.resting_hr),
          hrv_ms = COALESCE(EXCLUDED.hrv_ms, log.daily_health.hrv_ms),
          vo2max = COALESCE(EXCLUDED.vo2max, log.daily_health.vo2max),
          sleep_hours = COALESCE(EXCLUDED.sleep_hours, log.daily_health.sleep_hours),
          source = 'healthkit',
          imported_at = now();
        v_n1 := v_n1 + 1;
      END LOOP;
    END IF;

    IF jsonb_typeof(p_payload->'weights') = 'array' THEN
      IF jsonb_array_length(p_payload->'weights') > 200 THEN
        RETURN jsonb_build_object('ok', false, 'error', 'too_many', 'field', 'weights');
      END IF;
      FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'weights') LOOP
        v_at := (v_row->>'measured_at')::timestamptz;
        v_num := round((v_row->>'weight_lb')::numeric, 1);
        IF v_num BETWEEN 50 AND 600 AND v_at <= now() + interval '1 day'
           AND NOT EXISTS (
             SELECT 1 FROM log.weights w
             WHERE w.user_id = log.current_user_id() AND w.measured_at BETWEEN v_at - interval '2 minutes' AND v_at + interval '2 minutes'
               AND abs(w.weight_lb - v_num) < 0.15) THEN
          INSERT INTO log.weights (measured_at, weight_lb, notes) VALUES (v_at, v_num, 'Apple Health');
          v_n2 := v_n2 + 1;
        END IF;
      END LOOP;
    END IF;

    IF jsonb_typeof(p_payload->'body') = 'array' THEN
      IF jsonb_array_length(p_payload->'body') > 200 THEN
        RETURN jsonb_build_object('ok', false, 'error', 'too_many', 'field', 'body');
      END IF;
      FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'body') LOOP
        v_metric := v_row->>'metric';
        IF v_metric NOT IN ('body_fat_pct', 'lean_mass_lb') THEN
          RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'body.metric');
        END IF;
        v_at := (v_row->>'measured_at')::timestamptz;
        v_num := round((v_row->>'value')::numeric, 1);
        IF ((v_metric = 'body_fat_pct' AND v_num BETWEEN 2 AND 75) OR (v_metric = 'lean_mass_lb' AND v_num BETWEEN 50 AND 400))
           AND v_at <= now() + interval '1 day'
           AND NOT EXISTS (
             SELECT 1 FROM log.measurements m
             WHERE m.user_id = log.current_user_id() AND m.metric = v_metric
               AND m.measured_at BETWEEN v_at - interval '2 minutes' AND v_at + interval '2 minutes') THEN
          INSERT INTO log.measurements (measured_at, metric, value, unit, notes, logged_by)
          VALUES (v_at, v_metric, v_num, CASE v_metric WHEN 'body_fat_pct' THEN '%' ELSE 'lb' END, 'Apple Health', 'healthkit');
          v_n3 := v_n3 + 1;
        END IF;
      END LOOP;
    END IF;

    IF jsonb_typeof(p_payload->'workouts') = 'array' THEN
      IF jsonb_array_length(p_payload->'workouts') > 100 THEN
        RETURN jsonb_build_object('ok', false, 'error', 'too_many', 'field', 'workouts');
      END IF;
      FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'workouts') LOOP
        v_at := (v_row->>'started_at')::timestamptz;
        v_text := lower(left(trim(COALESCE(v_row->>'activity', 'other')), 60));
        IF v_at <= now() + interval '1 day'
           AND NOT EXISTS (
             SELECT 1 FROM log.workouts k
             WHERE k.user_id = log.current_user_id() AND k.activity = v_text
               AND k.started_at BETWEEN v_at - interval '1 minute' AND v_at + interval '1 minute') THEN
          INSERT INTO log.workouts (started_at, ended_at, activity, duration_min, distance_mi, active_kcal, avg_hr, max_hr, indoor, source)
          VALUES (
            v_at,
            CASE WHEN COALESCE(v_row->>'ended_at','') <> '' THEN (v_row->>'ended_at')::timestamptz END,
            v_text,
            CASE WHEN COALESCE(v_row->>'duration_min','') <> '' THEN round((v_row->>'duration_min')::numeric, 1) END,
            CASE WHEN COALESCE(v_row->>'distance_mi','') <> '' THEN round((v_row->>'distance_mi')::numeric, 2) END,
            CASE WHEN COALESCE(v_row->>'active_kcal','') <> '' THEN round((v_row->>'active_kcal')::numeric)::integer END,
            CASE WHEN COALESCE(v_row->>'avg_hr','') <> '' THEN round((v_row->>'avg_hr')::numeric)::integer END,
            CASE WHEN COALESCE(v_row->>'max_hr','') <> '' THEN round((v_row->>'max_hr')::numeric)::integer END,
            CASE WHEN COALESCE(v_row->>'indoor','') <> '' THEN (v_row->>'indoor')::boolean END,
            'Apple Health'
          )
          ON CONFLICT (user_id, started_at, activity, source) DO NOTHING;
          v_n4 := v_n4 + 1;
        END IF;
      END LOOP;
    END IF;

    RETURN jsonb_build_object('ok', true, 'action', 'health_sync', 'days', v_n1, 'weights', v_n2, 'body', v_n3, 'workouts', v_n4);

  ELSE
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_action', 'field', 'action');
  END CASE;

EXCEPTION
  WHEN check_violation OR invalid_text_representation OR numeric_value_out_of_range OR datetime_field_overflow THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed');
  WHEN others THEN
    RAISE;
END;
$function$;
