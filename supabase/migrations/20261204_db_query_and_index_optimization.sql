-- Optimize dashboard aggregate views and clean up redundant/split indexes.
--
-- 1. Materialize log.current_user_id() and log.current_tz() once per query in
--    log.daily_totals and log.weekly_summary. Because both helpers set
--    search_path, Postgres cannot inline them and was re-evaluating them per
--    row (scanning log.profile and log.owner hundreds of times per dashboard
--    refresh).
-- 2. Add a covering index on log.progress_photos(weight_id) for its FK.
-- 3. Replace split single-column (user_id) + (timestamp) indexes with composite
--    (user_id, timestamp DESC) indexes and drop 7 redundant user_id indexes
--    already covered by composite PKs/unique constraints.

CREATE OR REPLACE VIEW log.daily_totals AS
WITH u AS MATERIALIZED (
  SELECT log.current_user_id() AS id, log.current_tz() AS tz
)
SELECT
  (timezone(u.tz, m.eaten_at))::date AS date,
  COALESCE(sum(m.calories), (0)::numeric) AS calories,
  COALESCE(sum(m.protein_g), (0)::numeric) AS protein_g,
  COALESCE(sum(m.carbs_g), (0)::numeric) AS carbs_g,
  COALESCE(sum(m.fat_g), (0)::numeric) AS fat_g,
  COALESCE(sum(m.fiber_g), (0)::numeric) AS fiber_g,
  (count(*))::integer AS meal_count
FROM log.meals m
CROSS JOIN u
WHERE m.user_id = u.id
GROUP BY ((timezone(u.tz, m.eaten_at))::date);

CREATE OR REPLACE VIEW log.weekly_summary AS
WITH u AS MATERIALIZED (
  SELECT log.current_user_id() AS id, log.current_tz() AS tz
),
meal_days AS (
  SELECT
    (date_trunc('week'::text, timezone(u.tz, m.eaten_at)))::date AS week_start,
    (timezone(u.tz, m.eaten_at))::date AS day,
    sum(m.calories) AS calories,
    sum(m.protein_g) AS protein_g
  FROM log.meals m
  CROSS JOIN u
  WHERE m.user_id = u.id
  GROUP BY
    ((date_trunc('week'::text, timezone(u.tz, m.eaten_at)))::date),
    ((timezone(u.tz, m.eaten_at))::date)
),
meal_weeks AS (
  SELECT
    meal_days.week_start,
    avg(meal_days.calories) AS avg_daily_calories,
    avg(meal_days.protein_g) AS avg_protein_g,
    sum(meal_days.calories) AS calories,
    (count(*))::integer AS days_logged
  FROM meal_days
  GROUP BY meal_days.week_start
),
weight_weeks AS (
  SELECT
    (date_trunc('week'::text, timezone(u.tz, w.measured_at)))::date AS week_start,
    min(w.weight_lb) AS min_weight_lb,
    max(w.weight_lb) AS max_weight_lb,
    avg(w.weight_lb) AS avg_weight_lb
  FROM log.weights w
  CROSS JOIN u
  WHERE w.user_id = u.id
  GROUP BY ((date_trunc('week'::text, timezone(u.tz, w.measured_at)))::date)
)
SELECT
  COALESCE(m.week_start, w.week_start) AS week,
  m.avg_daily_calories,
  m.avg_protein_g,
  m.calories,
  m.days_logged,
  w.min_weight_lb,
  w.max_weight_lb,
  w.avg_weight_lb
FROM meal_weeks m
FULL JOIN weight_weeks w ON m.week_start = w.week_start;

-- Missing foreign-key covering index
CREATE INDEX IF NOT EXISTS progress_photos_weight_id_idx
  ON log.progress_photos (weight_id);

-- Composite (user_id, timestamp DESC) indexes replacing split single-column indexes
CREATE INDEX IF NOT EXISTS weights_user_measured_at_idx
  ON log.weights (user_id, measured_at DESC);

CREATE INDEX IF NOT EXISTS meals_user_eaten_at_idx
  ON log.meals (user_id, eaten_at DESC);

CREATE INDEX IF NOT EXISTS measurements_user_measured_at_idx
  ON log.measurements (user_id, measured_at DESC);

CREATE INDEX IF NOT EXISTS doses_user_taken_at_idx
  ON log.doses (user_id, taken_at DESC);

CREATE INDEX IF NOT EXISTS food_thoughts_user_thought_at_idx
  ON log.food_thoughts (user_id, thought_at DESC);

CREATE INDEX IF NOT EXISTS progress_photos_user_taken_at_idx
  ON log.progress_photos (user_id, taken_at DESC NULLS LAST, created_at DESC);

-- Drop redundant user_id indexes already covered by PKs or unique indexes
DROP INDEX IF EXISTS log.health_metrics_user_id_idx;
DROP INDEX IF EXISTS log.daily_health_user_id_idx;
DROP INDEX IF EXISTS log.workouts_user_id_idx;
DROP INDEX IF EXISTS log.checkins_user_id_idx;
DROP INDEX IF EXISTS log.dose_plan_user_id_idx;
DROP INDEX IF EXISTS log.side_effects_user_id_idx;
DROP INDEX IF EXISTS log.profile_user_id_idx;

-- Drop superseded single-column indexes replaced by composite indexes above
DROP INDEX IF EXISTS log.weights_user_id_idx;
DROP INDEX IF EXISTS log.weights_measured_at_idx;
DROP INDEX IF EXISTS log.meals_user_id_idx;
DROP INDEX IF EXISTS log.meals_eaten_at_idx;
DROP INDEX IF EXISTS log.measurements_user_id_idx;
DROP INDEX IF EXISTS log.doses_user_id_idx;
DROP INDEX IF EXISTS log.doses_taken_at_idx;
DROP INDEX IF EXISTS log.food_thoughts_user_id_idx;
DROP INDEX IF EXISTS log.food_thoughts_thought_at_idx;
DROP INDEX IF EXISTS log.progress_photos_user_id_idx;
DROP INDEX IF EXISTS log.progress_photos_taken_at_idx;
DROP INDEX IF EXISTS log.workouts_started_at_idx;
