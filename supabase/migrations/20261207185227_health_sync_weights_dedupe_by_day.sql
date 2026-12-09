-- health_sync weigh-ins: skip a reading already logged on the same Chicago day at the same
-- weight (within 0.15 lb), instead of only within 2 minutes. Some apps re-write the same
-- weigh-in to Apple Health on every sync, stamped with the sync time, which got past the
-- 2-minute check and stored up to 7 copies per day.
DO $mig$
DECLARE
  d text;
  old_check text := 'w.measured_at BETWEEN v_at - interval ''2 minutes'' AND v_at + interval ''2 minutes''';
  new_check text := '(w.measured_at AT TIME ZONE ''America/Chicago'')::date = (v_at AT TIME ZONE ''America/Chicago'')::date';
  old_note text := 'skipping any already logged within 2 minutes at the same weight';
  new_note text := 'skipping any already logged on the same Chicago day at the same weight (sync resends past days with run-time stamps)';
BEGIN
  d := pg_get_functiondef('public.log_write(text,jsonb)'::regprocedure);
  IF position(old_check in d) = 0 THEN
    RAISE EXCEPTION 'weights dedupe check not found; function changed';
  END IF;
  d := replace(replace(d, old_check, new_check), old_note, new_note);
  EXECUTE d;
END
$mig$;
