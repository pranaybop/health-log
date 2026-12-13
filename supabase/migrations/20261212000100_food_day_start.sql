-- Later day start for food (Account → "Day ends at").
--
-- A night owl's 1 AM snack belongs to the day they were still living, not the next one. The
-- person picks when their food day ends: midnight (default) up to 6 AM, saved as
-- profile.settings.day_start_hour through the existing account_setup action (no write change).
--
-- daily_totals and weekly_summary bucket meals by that shifted day. Weights in weekly_summary keep
-- the calendar day. log.daily_eating_window and the Health / MyFitnessPal import merges still use
-- calendar days (imports are replaced per calendar day; that stays as is).
--
-- Order-safe with 20261211235900 (security_invoker on these views): whatever reloptions a view has
-- when this runs are put back after the replace, because CREATE OR REPLACE VIEW resets them.
-- Grants are kept by CREATE OR REPLACE.

CREATE OR REPLACE FUNCTION log.current_day_start_hour()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
  SELECT LEAST(6, GREATEST(0, COALESCE((
    SELECT floor((p.settings->>'day_start_hour')::numeric)::integer
    FROM log.profile p
    WHERE p.user_id = log.current_user_id()
      AND jsonb_typeof(p.settings->'day_start_hour') = 'number'
  ), 0)))
$function$;

REVOKE ALL ON FUNCTION log.current_day_start_hour() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION log.current_day_start_hour() TO service_role;

DO $migration$
DECLARE
  v_totals text[] := (SELECT reloptions FROM pg_class WHERE oid = 'log.daily_totals'::regclass);
  v_weekly text[] := (SELECT reloptions FROM pg_class WHERE oid = 'log.weekly_summary'::regclass);
BEGIN
  CREATE OR REPLACE VIEW log.daily_totals AS
   WITH u AS MATERIALIZED (
           SELECT log.current_user_id() AS id,
              log.current_tz() AS tz,
              make_interval(hours => log.current_day_start_hour()) AS shift
          )
   SELECT timezone(u.tz, m.eaten_at - u.shift)::date AS date,
      COALESCE(sum(m.calories), 0::numeric) AS calories,
      COALESCE(sum(m.protein_g), 0::numeric) AS protein_g,
      COALESCE(sum(m.carbs_g), 0::numeric) AS carbs_g,
      COALESCE(sum(m.fat_g), 0::numeric) AS fat_g,
      COALESCE(sum(m.fiber_g), 0::numeric) AS fiber_g,
      count(*)::integer AS meal_count
     FROM log.meals m
       CROSS JOIN u
    WHERE m.user_id = u.id
    GROUP BY (timezone(u.tz, m.eaten_at - u.shift)::date);

  CREATE OR REPLACE VIEW log.weekly_summary AS
   WITH u AS MATERIALIZED (
           SELECT log.current_user_id() AS id,
              log.current_tz() AS tz,
              make_interval(hours => log.current_day_start_hour()) AS shift
          ), meal_days AS (
           SELECT date_trunc('week'::text, timezone(u.tz, m_1.eaten_at - u.shift))::date AS week_start,
              timezone(u.tz, m_1.eaten_at - u.shift)::date AS day,
              sum(m_1.calories) AS calories,
              sum(m_1.protein_g) AS protein_g
             FROM log.meals m_1
               CROSS JOIN u
            WHERE m_1.user_id = u.id
            GROUP BY (date_trunc('week'::text, timezone(u.tz, m_1.eaten_at - u.shift))::date), (timezone(u.tz, m_1.eaten_at - u.shift)::date)
          ), meal_weeks AS (
           SELECT meal_days.week_start,
              avg(meal_days.calories) AS avg_daily_calories,
              avg(meal_days.protein_g) AS avg_protein_g,
              sum(meal_days.calories) AS calories,
              count(*)::integer AS days_logged
             FROM meal_days
            GROUP BY meal_days.week_start
          ), weight_weeks AS (
           SELECT date_trunc('week'::text, timezone(u.tz, w_1.measured_at))::date AS week_start,
              min(w_1.weight_lb) AS min_weight_lb,
              max(w_1.weight_lb) AS max_weight_lb,
              avg(w_1.weight_lb) AS avg_weight_lb
             FROM log.weights w_1
               CROSS JOIN u
            WHERE w_1.user_id = u.id
            GROUP BY (date_trunc('week'::text, timezone(u.tz, w_1.measured_at))::date)
          )
   SELECT COALESCE(m.week_start, w.week_start) AS week,
      m.avg_daily_calories,
      m.avg_protein_g,
      m.calories,
      m.days_logged,
      w.min_weight_lb,
      w.max_weight_lb,
      w.avg_weight_lb
     FROM meal_weeks m
       FULL JOIN weight_weeks w ON m.week_start = w.week_start;

  IF v_totals IS NOT NULL THEN
    EXECUTE format('ALTER VIEW log.daily_totals SET (%s)', array_to_string(v_totals, ', '));
  END IF;
  IF v_weekly IS NOT NULL THEN
    EXECUTE format('ALTER VIEW log.weekly_summary SET (%s)', array_to_string(v_weekly, ', '));
  END IF;
END
$migration$;
