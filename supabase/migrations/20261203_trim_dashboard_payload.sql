-- Drop dashboard JSON keys nothing reads. Stored columns and the weekly_summary
-- view stay as they are (including workouts.max_hr and goals.due_on). Goals stay
-- ordered by due_on; that date is removed from the JSON.

CREATE OR REPLACE FUNCTION public.log_dashboard_payload()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
  WITH u AS (SELECT log.current_user_id() AS id, log.current_tz() AS tz)
  SELECT jsonb_build_object(
    'as_of', now(),
    'meals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.eaten_at) FROM (
      SELECT id, eaten_at, meal_type, item, quantity, calories, protein_g, carbs_g, fat_g, fiber_g, source, notes FROM log.meals WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'weights', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.measured_at) FROM (
      SELECT id, measured_at, weight_lb, notes FROM log.weights WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'doses', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.taken_at) FROM (
      SELECT id, taken_at, compound, dose_mg, units, site, skipped, notes FROM log.doses WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb),
    'daily_totals', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.date) FROM (
      SELECT date, calories, protein_g, carbs_g, fat_g, fiber_g, meal_count FROM log.daily_totals) t), '[]'::jsonb),
    'weekly_summary', COALESCE((SELECT jsonb_agg(row_to_json(t) ORDER BY t.week) FROM (
      SELECT week, avg_daily_calories, avg_protein_g, calories, days_logged, avg_weight_lb FROM log.weekly_summary) t), '[]'::jsonb),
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
      SELECT id, started_at, ended_at, activity, duration_min, distance_mi, active_kcal, avg_hr, indoor, source
      FROM log.workouts WHERE user_id = (SELECT id FROM u) ORDER BY started_at DESC LIMIT 25) t), '[]'::jsonb),
    'workout_count', (SELECT count(*)::int FROM log.workouts WHERE user_id = (SELECT id FROM u)),
    'health_span', (SELECT jsonb_build_object('first_day', min(day), 'days', count(*)::int)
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
    'goals', COALESCE((SELECT jsonb_agg((to_jsonb(t) - 'due_on') ORDER BY t.due_on NULLS LAST) FROM (
      SELECT id, kind, target, unit, notes, status, due_on FROM log.goals WHERE user_id = (SELECT id FROM u)) t), '[]'::jsonb)
  );
$function$;

REVOKE ALL ON FUNCTION public.log_dashboard_payload() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.log_dashboard_payload() FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_dashboard_payload() TO service_role;
