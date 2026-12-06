-- 2026-12-05: Daily ML predictions & discovered personal patterns surfaced in the Log app.

CREATE TABLE IF NOT EXISTS log.ml_predictions (
  day date PRIMARY KEY,
  sleep_crash_prob numeric,
  sleep_crash_level text CHECK (sleep_crash_level IS NULL OR sleep_crash_level IN ('low', 'moderate', 'high')),
  predicted_hrv_ms numeric,
  hrv_baseline_28d numeric,
  predicted_weight_delta_7d numeric,
  drivers jsonb NOT NULL DEFAULT '[]'::jsonb,
  patterns jsonb NOT NULL DEFAULT '[]'::jsonb,
  model_metrics jsonb NOT NULL DEFAULT '{}'::jsonb,
  generated_at timestamptz NOT NULL DEFAULT now(),
  user_id uuid DEFAULT log.current_user_id()
);

COMMENT ON TABLE log.ml_predictions IS
  'Daily ML forecast (next-day sleep-crash risk, predicted HRV, plain-English drivers, and verified personal patterns) surfaced in the Log app.';

ALTER TABLE log.ml_predictions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON log.ml_predictions FROM PUBLIC;
REVOKE ALL ON log.ml_predictions FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.log_dashboard_payload()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
  WITH u AS (SELECT log.current_user_id() AS id, log.current_tz() AS tz)
  SELECT jsonb_build_object(
    'as_of', now(),
    'user_id', (SELECT id FROM u),
    'meals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.eaten_at) FROM (
      SELECT id, eaten_at, meal_type, item, quantity, calories, protein_g, carbs_g, fat_g, fiber_g, source, notes FROM log.meals WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'weights', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.measured_at) FROM (
      SELECT id, measured_at, weight_lb, notes FROM log.weights WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'doses', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.taken_at) FROM (
      SELECT id, taken_at, compound, dose_mg, units, site, skipped, notes FROM log.doses WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'daily_totals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.date) FROM (
      SELECT date, calories, protein_g, carbs_g, fat_g, fiber_g, meal_count FROM log.daily_totals) t), '[]'::jsonb),
    'weekly_summary', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.week) FROM (
      SELECT week, avg_daily_calories, avg_protein_g, calories, days_logged, min_weight_lb, max_weight_lb, avg_weight_lb FROM log.weekly_summary) t), '[]'::jsonb),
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
      SELECT id, recorded_on, recorded_at, effect, severity, notes FROM log.side_effects WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'food_thoughts', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.thought_at) FROM (
      SELECT id, thought_at, strength, note FROM log.food_thoughts
      WHERE user_id = (SELECT id FROM u) AND thought_at >= now() - interval '180 days') t), '[]'::jsonb),
    'protocol', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.started_on NULLS LAST) FROM (
      SELECT id, compound, display_name, typical_dose_mg, units, frequency, status, half_life_hours, started_on, next_site, notes
      FROM log.protocol WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'dose_plan', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.planned_on) FROM (
      SELECT planned_on, week, compound, dose_mg, units, vial_draw, notes FROM log.dose_plan WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'vials', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.started_on NULLS LAST) FROM (
      SELECT id, compound, label, started_on, opened_at, total_mg, remaining_mg, total_units, remaining_units, concentration_mg_per_ml, expired_on, notes
      FROM log.vials WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'measurements', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.measured_at) FROM (
      SELECT id, measured_at, metric, value, unit, notes FROM log.measurements WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'profile', (SELECT to_jsonb(t) FROM (
      SELECT start_weight_lb, goal_weight_lb, height_in, notes, time_zone, display_name, settings, onboarded_at
      FROM log.profile WHERE user_id = (SELECT id FROM u)) t),
    'regimens', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.start_on) FROM (
      SELECT id, compound, display_name, dose_mg, units, every_days, days_on, days_off, time_of_day, start_on, end_on,
             concentration_mg_per_ml, sites, status, notes FROM log.regimen WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'goals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.due_on NULLS LAST) FROM (
      SELECT id, kind, target, unit, due_on, notes, status FROM log.goals WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'ml_prediction', (SELECT to_jsonb(t) FROM (
      SELECT day, sleep_crash_prob, sleep_crash_level, predicted_hrv_ms, hrv_baseline_28d,
             predicted_weight_delta_7d, drivers, patterns, model_metrics, generated_at
      FROM log.ml_predictions
      WHERE user_id = (SELECT id FROM u) OR user_id IS NULL
      ORDER BY day DESC LIMIT 1) t)
  );
$function$;
