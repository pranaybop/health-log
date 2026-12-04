-- Manual workout logging (primarily strength sessions on days Apple Watch wasn't worn).
--
-- Standalone *_for entry points so log_write and log_write_for do not change.
-- Uses source = 'manual' so rows never conflict with Apple Health imports.

CREATE OR REPLACE FUNCTION public.log_workout_log_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
  v_user uuid;
  v_activity text;
  v_duration numeric;
  v_kcal integer;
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
    COALESCE((p_payload->>'indoor')::boolean, true),
    'manual'
  )
  ON CONFLICT (user_id, started_at, activity, source) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'duplicate', 'field', 'started_at');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'workout_log', 'id', v_id, 'activity', v_activity, 'duration_min', round(v_duration, 1));
END $$;

CREATE OR REPLACE FUNCTION public.log_workout_delete_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
BEGIN
  PERFORM public.log_as(p_user);
  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  DELETE FROM log.workouts WHERE id = v_id AND user_id = log.current_user_id() AND source = 'manual';
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'workout_delete', 'id', v_id);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'public.log_workout_log_for(uuid, jsonb)',
    'public.log_workout_delete_for(uuid, jsonb)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f);
  END LOOP;
END $$;
