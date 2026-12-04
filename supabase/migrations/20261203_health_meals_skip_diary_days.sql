-- Apple Health meal totals now skip days that have individual foods from the MyFitnessPal
-- diary (log_mfp_diary_sync_for), so the same food is never stored twice. On those days the
-- diary's foods take each meal's time from Health instead.

CREATE OR REPLACE FUNCTION public.log_health_meals_sync_for(p_user uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_user uuid;
  v_tz text;
  v_from date;
  v_to date;
  v_row jsonb;
  v_at timestamptz;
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

  DELETE FROM log.meals
  WHERE user_id = v_user AND source = 'apple_health'
    AND (eaten_at AT TIME ZONE v_tz)::date BETWEEN v_from AND v_to;
  GET DIAGNOSTICS v_deleted = ROW_COUNT;

  FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'meals') LOOP
    BEGIN
      v_at := (v_row->>'eaten_at')::timestamptz;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'invalid eaten_at' USING ERRCODE = 'invalid_text_representation';
    END;
    IF v_at IS NULL OR (v_at AT TIME ZONE v_tz)::date NOT BETWEEN v_from AND v_to THEN
      RAISE EXCEPTION 'meal outside window' USING ERRCODE = 'check_violation';
    END IF;
    v_name := NULLIF(left(trim(COALESCE(v_row->>'meal', '')), 60), '');
    v_app := NULLIF(left(trim(COALESCE(v_row->>'source_app', '')), 60), '');
    v_type := CASE lower(COALESCE(v_name, ''))
      WHEN 'breakfast' THEN 'breakfast' WHEN 'lunch' THEN 'lunch' WHEN 'dinner' THEN 'dinner'
      WHEN 'snack' THEN 'snack' WHEN 'snacks' THEN 'snack' ELSE NULL END;
    -- A day with individual foods from the MyFitnessPal diary keeps those instead; the diary has
    -- no times, so its foods for this meal take the meal's time from Health.
    IF EXISTS (SELECT 1 FROM log.meals m WHERE m.user_id = v_user AND m.source = 'myfitnesspal'
               AND (m.eaten_at AT TIME ZONE v_tz)::date = (v_at AT TIME ZONE v_tz)::date) THEN
      IF v_type IS NOT NULL THEN
        UPDATE log.meals m SET eaten_at = v_at
        WHERE m.user_id = v_user AND m.source = 'myfitnesspal' AND m.meal_type = v_type
          AND (m.eaten_at AT TIME ZONE v_tz)::date = (v_at AT TIME ZONE v_tz)::date;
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
END $$;

DO $$
BEGIN
  REVOKE ALL ON FUNCTION public.log_health_meals_sync_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.log_health_meals_sync_for(uuid, jsonb) TO service_role;
END $$;
