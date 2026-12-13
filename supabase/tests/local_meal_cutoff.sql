-- Run after 20261213000100 on a test database. No private records are read.
BEGIN;
SET LOCAL TIME ZONE 'Asia/Tokyo';
DO $test$
DECLARE
  sample record;
  actual date;
BEGIN
  FOR sample IN SELECT * FROM (VALUES
    ('2026-03-08 01:59-06'::timestamptz, 3, '2026-03-07'::date),
    ('2026-03-08 03:00-05', 3, '2026-03-08'),
    ('2026-03-08 03:30-05', 3, '2026-03-08'),
    ('2026-11-01 01:30-05', 3, '2026-10-31'),
    ('2026-11-01 01:30-06', 3, '2026-10-31'),
    ('2026-11-01 02:30-06', 3, '2026-10-31'),
    ('2026-11-01 03:00-06', 3, '2026-11-01'),
    ('2026-11-02 00:01-06', 0, '2026-11-02'),
    ('2026-11-02 00:01-06', 3, '2026-11-01')
  ) q(instant, cutoff, expected)
  LOOP
    actual := log.meal_local_day(sample.instant, 'America/Chicago', sample.cutoff);
    IF actual IS DISTINCT FROM sample.expected THEN
      RAISE EXCEPTION 'For % with cutoff %, got % instead of %', sample.instant, sample.cutoff, actual, sample.expected;
    END IF;
  END LOOP;
  IF position('meal_local_day' in pg_get_viewdef('log.daily_totals'::regclass)) = 0
     OR position('meal_local_day' in pg_get_viewdef('log.weekly_summary'::regclass)) = 0 THEN
     RAISE EXCEPTION 'Both summaries must use the local clock cutoff';
  END IF;
END
$test$;
ROLLBACK;
