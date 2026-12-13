-- Follow-up to 20261212000100. Keep the cutoff at the same local hour on
-- both daylight-saving changes. Weights still follow the calendar day.
CREATE OR REPLACE FUNCTION log.meal_local_day(instant timestamptz, tz text, cutoff integer)
RETURNS date
LANGUAGE sql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
  SELECT (timezone(tz, instant) - make_interval(hours => cutoff))::date
$function$;

REVOKE ALL ON FUNCTION log.meal_local_day(timestamptz, text, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION log.meal_local_day(timestamptz, text, integer) TO service_role;

-- As in the original migration, preserve both views' options on replacement.
DO $migration$
DECLARE
  v_totals text[] := (SELECT reloptions FROM pg_class WHERE oid = 'log.daily_totals'::regclass);
  v_weekly text[] := (SELECT reloptions FROM pg_class WHERE oid = 'log.weekly_summary'::regclass);
BEGIN
  CREATE OR REPLACE VIEW log.daily_totals AS
   WITH u AS MATERIALIZED (
           SELECT log.current_user_id() AS id,
              log.current_tz() AS tz,
              log.current_day_start_hour() AS cutoff
          )
   SELECT log.meal_local_day(m.eaten_at, u.tz, u.cutoff) AS date,
      COALESCE(sum(m.calories), 0::numeric) AS calories,
      COALESCE(sum(m.protein_g), 0::numeric) AS protein_g,
      COALESCE(sum(m.carbs_g), 0::numeric) AS carbs_g,
      COALESCE(sum(m.fat_g), 0::numeric) AS fat_g,
      COALESCE(sum(m.fiber_g), 0::numeric) AS fiber_g,
      count(*)::integer AS meal_count
     FROM log.meals m
       CROSS JOIN u
    WHERE m.user_id = u.id
    GROUP BY (log.meal_local_day(m.eaten_at, u.tz, u.cutoff));

  CREATE OR REPLACE VIEW log.weekly_summary AS
   WITH u AS MATERIALIZED (
           SELECT log.current_user_id() AS id,
              log.current_tz() AS tz,
              log.current_day_start_hour() AS cutoff
          ), meal_days AS (
           SELECT date_trunc('week', log.meal_local_day(m_1.eaten_at, u.tz, u.cutoff)::timestamp)::date AS week_start,
              log.meal_local_day(m_1.eaten_at, u.tz, u.cutoff) AS day,
              sum(m_1.calories) AS calories,
              sum(m_1.protein_g) AS protein_g
             FROM log.meals m_1
               CROSS JOIN u
            WHERE m_1.user_id = u.id
            GROUP BY (date_trunc('week', log.meal_local_day(m_1.eaten_at, u.tz, u.cutoff)::timestamp)::date), (log.meal_local_day(m_1.eaten_at, u.tz, u.cutoff))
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
