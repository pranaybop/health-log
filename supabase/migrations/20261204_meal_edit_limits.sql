-- meal_update used tighter macro ceilings than meal_log, so a meal that logged
-- (protein 500, carbs 1000, fat 500, fiber 200) could not be edited.
-- Same ceilings as public.log_meal_for.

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
     OR (v_pro IS NOT NULL AND (v_pro < 0 OR v_pro > 500))
     OR (v_carb IS NOT NULL AND (v_carb < 0 OR v_carb > 1000))
     OR (v_fat IS NOT NULL AND (v_fat < 0 OR v_fat > 500))
     OR (v_fib IS NOT NULL AND (v_fib < 0 OR v_fib > 200)) THEN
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

DO $$
BEGIN
  REVOKE ALL ON FUNCTION public.log_meal_update_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.log_meal_update_for(uuid, jsonb) TO service_role;
END $$;
