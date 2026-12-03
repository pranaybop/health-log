-- Individual foods from the MyFitnessPal diary, read from its website by an OpenBot agent.
--
-- Apple Health only gets meal totals from MyFitnessPal. The agent reads the diary page for a day
-- and calls log_mfp_diary_sync_for with every food on it. For that day this replaces the
-- 'myfitnesspal' rows and removes the per-meal 'apple_health' rows they supersede, in one
-- transaction. log_health_meals_sync_for then skips days that have foods, so nothing doubles.
-- Each food keeps its meal's time from Apple Health when there was one, else a usual time.

CREATE OR REPLACE FUNCTION public.log_mfp_diary_sync_for(p_user uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_user uuid;
  v_tz text;
  v_day date;
  v_row jsonb;
  v_meal text;
  v_type text;
  v_at timestamptz;
  v_times jsonb := '{}'::jsonb;
  v_deleted integer := 0;
  v_superseded integer := 0;
  v_n integer := 0;
BEGIN
  PERFORM public.log_as(p_user);
  v_user := log.current_user_id();
  v_tz := log.current_tz();
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_user');
  END IF;
  BEGIN
    v_day := (p_payload->>'day')::date;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'day');
  END;
  IF v_day IS NULL OR v_day > (now() AT TIME ZONE v_tz)::date + 1 OR v_day < DATE '2015-01-01' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'day');
  END IF;
  IF jsonb_typeof(p_payload->'foods') IS DISTINCT FROM 'array' OR jsonb_array_length(p_payload->'foods') > 200 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_list', 'field', 'foods');
  END IF;

  -- The meal times Apple Health had for this day, before those rows go.
  SELECT COALESCE(jsonb_object_agg(meal_type, at), '{}'::jsonb) INTO v_times FROM (
    SELECT meal_type, min(eaten_at) AS at FROM log.meals
    WHERE user_id = v_user AND source = 'apple_health' AND meal_type IS NOT NULL
      AND (eaten_at AT TIME ZONE v_tz)::date = v_day
    GROUP BY meal_type) t;

  DELETE FROM log.meals
  WHERE user_id = v_user AND source = 'myfitnesspal' AND (eaten_at AT TIME ZONE v_tz)::date = v_day;
  GET DIAGNOSTICS v_deleted = ROW_COUNT;

  IF jsonb_array_length(p_payload->'foods') > 0 THEN
    DELETE FROM log.meals
    WHERE user_id = v_user AND source = 'apple_health' AND (eaten_at AT TIME ZONE v_tz)::date = v_day;
    GET DIAGNOSTICS v_superseded = ROW_COUNT;
  END IF;

  FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'foods') LOOP
    v_meal := lower(trim(COALESCE(v_row->>'meal', '')));
    v_type := CASE v_meal WHEN 'breakfast' THEN 'breakfast' WHEN 'lunch' THEN 'lunch' WHEN 'dinner' THEN 'dinner'
      WHEN 'snack' THEN 'snack' WHEN 'snacks' THEN 'snack' ELSE NULL END;
    v_at := COALESCE(
      (v_times->>COALESCE(v_type, ''))::timestamptz,
      (v_day + CASE v_type WHEN 'breakfast' THEN time '08:00' WHEN 'lunch' THEN time '12:30'
                           WHEN 'dinner' THEN time '19:00' ELSE time '15:00' END) AT TIME ZONE v_tz);
    IF NULLIF(trim(COALESCE(v_row->>'name', '')), '') IS NULL THEN
      RAISE EXCEPTION 'food name required' USING ERRCODE = 'not_null_violation';
    END IF;
    INSERT INTO log.meals (eaten_at, meal_type, item, quantity, calories, protein_g, carbs_g, fat_g, fiber_g, source, notes, logged_by)
    VALUES (
      v_at, v_type,
      left(trim(v_row->>'name'), 200),
      NULLIF(left(trim(COALESCE(v_row->>'quantity', '')), 80), ''),
      LEAST(GREATEST(NULLIF(v_row->>'calories', '')::numeric, 0), 20000),
      LEAST(GREATEST(NULLIF(v_row->>'protein_g', '')::numeric, 0), 2000),
      LEAST(GREATEST(NULLIF(v_row->>'carbs_g', '')::numeric, 0), 2000),
      LEAST(GREATEST(NULLIF(v_row->>'fat_g', '')::numeric, 0), 2000),
      LEAST(GREATEST(NULLIF(v_row->>'fiber_g', '')::numeric, 0), 2000),
      'myfitnesspal',
      'From the MyFitnessPal diary' || COALESCE(' (' || NULLIF(trim(v_row->>'meal'), '') || ')', ''),
      'openbot'
    );
    v_n := v_n + 1;
  END LOOP;

  RETURN jsonb_build_object('ok', true, 'action', 'mfp_diary', 'day', v_day, 'foods', v_n,
                            'replaced', v_deleted, 'superseded_meal_totals', v_superseded);
EXCEPTION
  WHEN check_violation OR invalid_text_representation OR numeric_value_out_of_range OR datetime_field_overflow OR not_null_violation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed');
END $$;

DO $$
BEGIN
  REVOKE ALL ON FUNCTION public.log_mfp_diary_sync_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.log_mfp_diary_sync_for(uuid, jsonb) TO service_role;
END $$;
