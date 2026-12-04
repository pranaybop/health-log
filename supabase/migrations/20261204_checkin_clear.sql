-- Check-in fields the form can empty. A key sent as null (or blank) clears that column.
-- A key left out keeps the stored value, so a partial checkin_upsert does not blank the rest.

DO $$
DECLARE
  d text := pg_get_functiondef('public.log_write(text,jsonb)'::regprocedure);
  old_nums text := $old$sleep_hours = COALESCE(EXCLUDED.sleep_hours, log.checkins.sleep_hours),
      exercise_minutes = COALESCE(EXCLUDED.exercise_minutes, log.checkins.exercise_minutes),
      steps = COALESCE(EXCLUDED.steps, log.checkins.steps),
      resting_hr = COALESCE(EXCLUDED.resting_hr, log.checkins.resting_hr),
      active_calories = COALESCE(EXCLUDED.active_calories, log.checkins.active_calories),$old$;
  new_nums text := $new$sleep_hours = CASE WHEN p_payload ? 'sleep_hours' THEN EXCLUDED.sleep_hours ELSE log.checkins.sleep_hours END,
      exercise_minutes = CASE WHEN p_payload ? 'exercise_minutes' THEN EXCLUDED.exercise_minutes ELSE log.checkins.exercise_minutes END,
      steps = CASE WHEN p_payload ? 'steps' THEN EXCLUDED.steps ELSE log.checkins.steps END,
      resting_hr = CASE WHEN p_payload ? 'resting_hr' THEN EXCLUDED.resting_hr ELSE log.checkins.resting_hr END,
      active_calories = CASE WHEN p_payload ? 'active_calories' THEN EXCLUDED.active_calories ELSE log.checkins.active_calories END,$new$;
  old_notes text := $old$notes = COALESCE(EXCLUDED.notes, log.checkins.notes),$old$;
  new_notes text := $new$notes = CASE WHEN p_payload ? 'notes' THEN EXCLUDED.notes ELSE log.checkins.notes END,$new$;
BEGIN
  IF (length(d) - length(replace(d, old_nums, ''))) / length(old_nums) <> 1 THEN
    RAISE EXCEPTION 'checkin clear: expected the numeric block once';
  END IF;
  IF (length(d) - length(replace(d, old_notes, ''))) / length(old_notes) <> 1 THEN
    RAISE EXCEPTION 'checkin clear: expected the notes line once';
  END IF;
  d := replace(d, old_nums, new_nums);
  d := replace(d, old_notes, new_notes);
  EXECUTE d;
END $$;
