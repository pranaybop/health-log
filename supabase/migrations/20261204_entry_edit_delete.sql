-- Editing and deleting logged weigh-ins, meals, food thoughts, side effects, and measurements.
--
-- Standalone *_for entry points (like vial_update / meal_log) so log_write and log_write_for do
-- not change. Every statement scopes to id AND user_id = log.current_user_id().

CREATE OR REPLACE FUNCTION public.log_weight_update_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
  v_lb numeric;
  v_at timestamptz;
BEGIN
  PERFORM public.log_as(p_user);

  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  IF COALESCE(p_payload->>'weight_lb', '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'weight_lb');
  END IF;
  BEGIN
    v_lb := (p_payload->>'weight_lb')::numeric;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'weight_lb');
  END;
  IF v_lb < 50 OR v_lb > 600 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'weight_lb');
  END IF;

  IF COALESCE(p_payload->>'measured_at', '') <> '' THEN
    BEGIN
      v_at := (p_payload->>'measured_at')::timestamptz;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'measured_at');
    END;
    IF v_at > now() THEN
      RETURN jsonb_build_object('ok', false, 'error', 'in_future', 'field', 'measured_at');
    END IF;
  END IF;

  UPDATE log.weights SET
    weight_lb = round(v_lb, 2),
    measured_at = COALESCE(v_at, measured_at),
    notes = NULLIF(left(p_payload->>'notes', 2000), '')
  WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'weight_update', 'id', v_id, 'weight_lb', round(v_lb, 2));
END $$;

CREATE OR REPLACE FUNCTION public.log_weight_delete_for(p_user uuid, p_payload jsonb) RETURNS jsonb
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

  DELETE FROM log.weights WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'weight_delete', 'id', v_id);
END $$;

CREATE OR REPLACE FUNCTION public.log_meal_update_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
  v_item text;
  v_type text;
  v_at timestamptz;
  v_cal numeric;
  v_pro numeric;
  v_carb numeric;
  v_fat numeric;
  v_fib numeric;
BEGIN
  PERFORM public.log_as(p_user);

  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  v_item := btrim(COALESCE(p_payload->>'item', ''));
  IF v_item = '' OR length(v_item) > 200 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_item', 'field', 'item');
  END IF;

  v_type := NULLIF(lower(btrim(COALESCE(p_payload->>'meal_type', ''))), '');
  IF v_type IS NOT NULL AND v_type NOT IN ('breakfast', 'lunch', 'dinner', 'snack') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'meal_type');
  END IF;

  IF COALESCE(p_payload->>'eaten_at', '') <> '' THEN
    BEGIN
      v_at := (p_payload->>'eaten_at')::timestamptz;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'eaten_at');
    END;
    IF v_at > now() + interval '5 minutes' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'in_future', 'field', 'eaten_at');
    END IF;
  END IF;

  BEGIN
    v_cal := CASE WHEN COALESCE(p_payload->>'calories', '') <> '' THEN (p_payload->>'calories')::numeric END;
    v_pro := CASE WHEN COALESCE(p_payload->>'protein_g', '') <> '' THEN (p_payload->>'protein_g')::numeric END;
    v_carb := CASE WHEN COALESCE(p_payload->>'carbs_g', '') <> '' THEN (p_payload->>'carbs_g')::numeric END;
    v_fat := CASE WHEN COALESCE(p_payload->>'fat_g', '') <> '' THEN (p_payload->>'fat_g')::numeric END;
    v_fib := CASE WHEN COALESCE(p_payload->>'fiber_g', '') <> '' THEN (p_payload->>'fiber_g')::numeric END;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_number');
  END;

  IF (v_cal IS NOT NULL AND (v_cal < 0 OR v_cal > 5000))
     OR (v_pro IS NOT NULL AND (v_pro < 0 OR v_pro > 400))
     OR (v_carb IS NOT NULL AND (v_carb < 0 OR v_carb > 800))
     OR (v_fat IS NOT NULL AND (v_fat < 0 OR v_fat > 300))
     OR (v_fib IS NOT NULL AND (v_fib < 0 OR v_fib > 150)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'out_of_range');
  END IF;

  UPDATE log.meals SET
    item = v_item,
    quantity = NULLIF(left(btrim(COALESCE(p_payload->>'quantity', '')), 100), ''),
    meal_type = v_type,
    eaten_at = COALESCE(v_at, eaten_at),
    calories = v_cal,
    protein_g = v_pro,
    carbs_g = v_carb,
    fat_g = v_fat,
    fiber_g = v_fib,
    notes = NULLIF(left(p_payload->>'notes', 2000), '')
  WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'meal_update', 'id', v_id);
END $$;

CREATE OR REPLACE FUNCTION public.log_meal_delete_for(p_user uuid, p_payload jsonb) RETURNS jsonb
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

  DELETE FROM log.meals WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'meal_delete', 'id', v_id);
END $$;

CREATE OR REPLACE FUNCTION public.log_food_thought_delete_for(p_user uuid, p_payload jsonb) RETURNS jsonb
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

  DELETE FROM log.food_thoughts WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'food_thought_delete', 'id', v_id);
END $$;

CREATE OR REPLACE FUNCTION public.log_side_effect_delete_for(p_user uuid, p_payload jsonb) RETURNS jsonb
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

  DELETE FROM log.side_effects WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'side_effect_delete', 'id', v_id);
END $$;

CREATE OR REPLACE FUNCTION public.log_measurement_delete_for(p_user uuid, p_payload jsonb) RETURNS jsonb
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

  DELETE FROM log.measurements WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'measurement_delete', 'id', v_id);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'public.log_weight_update_for(uuid, jsonb)',
    'public.log_weight_delete_for(uuid, jsonb)',
    'public.log_meal_update_for(uuid, jsonb)',
    'public.log_meal_delete_for(uuid, jsonb)',
    'public.log_food_thought_delete_for(uuid, jsonb)',
    'public.log_side_effect_delete_for(uuid, jsonb)',
    'public.log_measurement_delete_for(uuid, jsonb)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f);
  END LOOP;
END $$;
