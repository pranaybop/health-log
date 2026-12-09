-- HealthKit reports both denied nutrition reads and absent samples as an empty result.
-- Merge samples the phone can see and leave unobserved meals and nutrients in place.
ALTER TABLE log.meals ADD COLUMN IF NOT EXISTS health_import_key text;

CREATE UNIQUE INDEX IF NOT EXISTS meals_health_import_key_idx
ON log.meals (user_id, health_import_key)
WHERE source = 'apple_health' AND health_import_key IS NOT NULL;

CREATE OR REPLACE FUNCTION public.log_health_meals_merge_for(p_user uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_user uuid;
  v_tz text;
  v_from date;
  v_to date;
  v_from_ts timestamptz;
  v_to_ts timestamptz;
  v_mfp_days date[];
  v_row jsonb;
  v_at timestamptz;
  v_day date;
  v_day_start timestamptz;
  v_day_end timestamptz;
  v_name text;
  v_type text;
  v_app text;
  v_bundle text;
  v_item text;
  v_key text;
  v_id log.meals.id%TYPE;
  v_calories numeric;
  v_protein numeric;
  v_carbs numeric;
  v_fat numeric;
  v_fiber numeric;
  v_n integer := 0;
BEGIN
  PERFORM public.log_as(p_user);
  v_user := log.current_user_id();
  v_tz := log.current_tz();
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no_user');
  END IF;
  v_from := (p_payload->>'from')::date;
  v_to := (p_payload->>'to')::date;
  IF v_from IS NULL OR v_to IS NULL OR v_to < v_from OR v_to - v_from > 31
     OR v_to > (now() AT TIME ZONE v_tz)::date + 1 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_window', 'field', 'from');
  END IF;
  IF jsonb_typeof(p_payload->'meals') IS DISTINCT FROM 'array' OR jsonb_array_length(p_payload->'meals') > 400 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_list', 'field', 'meals');
  END IF;
  IF jsonb_array_length(p_payload->'meals') = 0 THEN
    RETURN jsonb_build_object('ok', true, 'action', 'health_meals', 'deleted', 0, 'meals', 0);
  END IF;

  -- Serialize imports for this user, including older clients that lack a stable source key.
  PERFORM pg_advisory_xact_lock(hashtextextended('log.health_meals:' || v_user::text, 0));
  v_from_ts := v_from::timestamp AT TIME ZONE v_tz;
  v_to_ts := (v_to + 1)::timestamp AT TIME ZONE v_tz;
  SELECT COALESCE(array_agg(DISTINCT (m.eaten_at AT TIME ZONE v_tz)::date), ARRAY[]::date[])
  INTO v_mfp_days
  FROM log.meals m
  WHERE m.user_id = v_user
    AND m.source = 'myfitnesspal'
    AND m.eaten_at >= v_from_ts
    AND m.eaten_at < v_to_ts;

  FOR v_row IN SELECT value FROM jsonb_array_elements(p_payload->'meals') LOOP
    v_at := (v_row->>'eaten_at')::timestamptz;
    v_day := (v_at AT TIME ZONE v_tz)::date;
    IF v_at IS NULL OR v_day NOT BETWEEN v_from AND v_to THEN
      RAISE EXCEPTION 'meal outside window' USING ERRCODE = 'check_violation';
    END IF;
    v_day_start := v_day::timestamp AT TIME ZONE v_tz;
    v_day_end := (v_day + 1)::timestamp AT TIME ZONE v_tz;
    v_name := NULLIF(left(trim(COALESCE(v_row->>'meal', '')), 60), '');
    v_app := NULLIF(left(trim(COALESCE(v_row->>'source_app', '')), 60), '');
    v_bundle := NULLIF(left(trim(COALESCE(v_row->>'source_bundle', '')), 180), '');
    v_item := COALESCE(v_name, 'Food') || COALESCE(' (' || v_app || ')', '');
    v_type := CASE lower(COALESCE(v_name, ''))
      WHEN 'breakfast' THEN 'breakfast' WHEN 'lunch' THEN 'lunch' WHEN 'dinner' THEN 'dinner'
      WHEN 'snack' THEN 'snack' WHEN 'snacks' THEN 'snack' ELSE NULL END;

    -- Food-level diary rows take precedence. Keep the existing Apple Health timing update.
    IF v_day = ANY (v_mfp_days) THEN
      IF v_type IS NOT NULL THEN
        UPDATE log.meals m SET eaten_at = v_at
        WHERE m.user_id = v_user
          AND m.source = 'myfitnesspal'
          AND m.meal_type = v_type
          AND m.eaten_at >= v_day_start
          AND m.eaten_at < v_day_end;
      END IF;
      CONTINUE;
    END IF;

    -- Match the same groups as the phone: named meals by local day, unnamed meals by
    -- timestamp, with the food app's bundle identifying the source even if its name changes.
    v_key := CASE WHEN v_bundle IS NULL THEN NULL
      WHEN v_name IS NOT NULL THEN jsonb_build_array(v_bundle, v_day, lower(v_name))::text
      ELSE jsonb_build_array(v_bundle, EXTRACT(EPOCH FROM v_at)::bigint)::text END;
    SELECT m.id INTO v_id
    FROM log.meals m
    WHERE m.user_id = v_user AND m.source = 'apple_health' AND m.health_import_key = v_key;
    IF v_id IS NULL THEN
      -- Rows written by older versions have no bundle identity. Adopt a matching row in
      -- place and keep its ID. Older versions can still update rows created by this version.
      SELECT m.id INTO v_id
      FROM log.meals m
      WHERE m.user_id = v_user
        AND m.source = 'apple_health'
        AND (v_key IS NULL OR m.health_import_key IS NULL)
        AND m.eaten_at >= v_day_start
        AND m.eaten_at < v_day_end
        AND lower(m.item) = lower(v_item)
        AND (v_name IS NOT NULL OR m.eaten_at = v_at)
      ORDER BY m.eaten_at, m.id
      LIMIT 1;
    END IF;

    -- Lack of a field is different from an observed zero.
    v_calories := NULLIF(v_row->>'calories', '')::numeric;
    v_protein := NULLIF(v_row->>'protein_g', '')::numeric;
    v_carbs := NULLIF(v_row->>'carbs_g', '')::numeric;
    v_fat := NULLIF(v_row->>'fat_g', '')::numeric;
    v_fiber := NULLIF(v_row->>'fiber_g', '')::numeric;
    v_calories := CASE WHEN v_calories IS NOT NULL THEN LEAST(GREATEST(v_calories, 0), 20000) END;
    v_protein := CASE WHEN v_protein IS NOT NULL THEN LEAST(GREATEST(v_protein, 0), 2000) END;
    v_carbs := CASE WHEN v_carbs IS NOT NULL THEN LEAST(GREATEST(v_carbs, 0), 2000) END;
    v_fat := CASE WHEN v_fat IS NOT NULL THEN LEAST(GREATEST(v_fat, 0), 2000) END;
    v_fiber := CASE WHEN v_fiber IS NOT NULL THEN LEAST(GREATEST(v_fiber, 0), 2000) END;

    IF v_id IS NULL THEN
      INSERT INTO log.meals (
        user_id, eaten_at, meal_type, item, calories, protein_g, carbs_g, fat_g, fiber_g,
        source, notes, logged_by, health_import_key
      ) VALUES (
        v_user, v_at, v_type, v_item, COALESCE(v_calories, 0), COALESCE(v_protein, 0),
        COALESCE(v_carbs, 0), COALESCE(v_fat, 0), COALESCE(v_fiber, 0), 'apple_health',
        'From ' || COALESCE(v_app, 'a food app') || ' via Apple Health', 'healthkit', v_key
      );
    ELSE
      UPDATE log.meals m SET
        eaten_at = v_at,
        meal_type = v_type,
        item = v_item,
        calories = COALESCE(v_calories, m.calories),
        protein_g = COALESCE(v_protein, m.protein_g),
        carbs_g = COALESCE(v_carbs, m.carbs_g),
        fat_g = COALESCE(v_fat, m.fat_g),
        fiber_g = COALESCE(v_fiber, m.fiber_g),
        health_import_key = COALESCE(v_key, m.health_import_key)
      WHERE m.id = v_id AND m.user_id = v_user;
    END IF;
    v_n := v_n + 1;
  END LOOP;

  RETURN jsonb_build_object('ok', true, 'action', 'health_meals', 'deleted', 0, 'meals', v_n);
EXCEPTION
  WHEN check_violation OR invalid_text_representation OR numeric_value_out_of_range OR
       datetime_field_overflow OR invalid_datetime_format OR not_null_violation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'validation_failed');
END $function$;

-- Older Edge Function deployments still call this name.
CREATE OR REPLACE FUNCTION public.log_health_meals_sync_for(p_user uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
  SELECT public.log_health_meals_merge_for(p_user, p_payload);
$function$;

REVOKE ALL ON FUNCTION public.log_health_meals_merge_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_health_meals_merge_for(uuid, jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.log_health_meals_sync_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_health_meals_sync_for(uuid, jsonb) TO service_role;
