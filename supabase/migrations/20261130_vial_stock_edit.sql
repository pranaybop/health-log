-- Vial stock and vial edits.
--
-- "Add a vial" on the Log tab starts an opened vial (vial_start, unchanged). These two cover
-- the rest: stock that is still sealed, and fixing a vial after it was added.
--
-- Both are their own *_for entry points, like meal_log and regimen_set, so log_write and
-- log_write_for do not change.

CREATE OR REPLACE FUNCTION public.log_vial_stock_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
  v_compound text;
  v_mg numeric;
  v_units numeric;
  v_conc numeric;
  v_day date;
BEGIN
  PERFORM public.log_as(p_user);

  v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
  IF v_compound NOT IN ('tirzepatide','retatrutide','semaglutide','tesamorelin') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
  END IF;

  IF COALESCE(p_payload->>'total_mg','') <> '' THEN
    BEGIN
      v_mg := (p_payload->>'total_mg')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'total_mg');
    END;
    IF v_mg <= 0 OR v_mg > 10000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_mg');
    END IF;
  END IF;

  IF COALESCE(p_payload->>'total_units','') <> '' THEN
    BEGIN
      v_units := (p_payload->>'total_units')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'total_units');
    END;
    IF v_units <= 0 OR v_units > 100000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_units');
    END IF;
  END IF;

  IF v_mg IS NULL AND v_units IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'total_mg');
  END IF;

  IF COALESCE(p_payload->>'concentration_mg_per_ml','') <> '' THEN
    BEGIN
      v_conc := (p_payload->>'concentration_mg_per_ml')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'concentration_mg_per_ml');
    END;
    IF v_conc <= 0 OR v_conc > 1000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'concentration_mg_per_ml');
    END IF;
  END IF;

  IF COALESCE(p_payload->>'expired_on','') <> '' THEN
    BEGIN
      v_day := (p_payload->>'expired_on')::date;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'expired_on');
    END;
  END IF;

  -- No started_on and no opened_at: this vial is still sealed.
  INSERT INTO log.vials (
    compound, label, total_mg, remaining_mg, total_units, remaining_units,
    concentration_mg_per_ml, expired_on, notes, logged_by
  )
  VALUES (
    v_compound,
    NULLIF(left(trim(COALESCE(p_payload->>'label','')), 80), ''),
    v_mg, v_mg, v_units, v_units,
    v_conc, v_day,
    NULLIF(left(p_payload->>'notes', 2000), ''),
    'log-app'
  )
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('ok', true, 'action', 'vial_stock', 'id', v_id, 'compound', v_compound);
END $$;

CREATE OR REPLACE FUNCTION public.log_vial_update_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
  v_compound text;
  v_mg numeric;
  v_rem_mg numeric;
  v_units numeric;
  v_rem_units numeric;
  v_conc numeric;
  v_day date;
BEGIN
  PERFORM public.log_as(p_user);

  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
  IF v_compound NOT IN ('tirzepatide','retatrutide','semaglutide','tesamorelin') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
  END IF;

  IF COALESCE(p_payload->>'total_mg','') <> '' THEN
    BEGIN
      v_mg := (p_payload->>'total_mg')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'total_mg');
    END;
    IF v_mg <= 0 OR v_mg > 10000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_mg');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'remaining_mg','') <> '' THEN
    BEGIN
      v_rem_mg := (p_payload->>'remaining_mg')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'remaining_mg');
    END;
    IF v_rem_mg < 0 OR v_rem_mg > 10000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'remaining_mg');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'total_units','') <> '' THEN
    BEGIN
      v_units := (p_payload->>'total_units')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'total_units');
    END;
    IF v_units <= 0 OR v_units > 100000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'total_units');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'remaining_units','') <> '' THEN
    BEGIN
      v_rem_units := (p_payload->>'remaining_units')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'remaining_units');
    END;
    IF v_rem_units < 0 OR v_rem_units > 100000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'remaining_units');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'concentration_mg_per_ml','') <> '' THEN
    BEGIN
      v_conc := (p_payload->>'concentration_mg_per_ml')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'concentration_mg_per_ml');
    END;
    IF v_conc <= 0 OR v_conc > 1000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'concentration_mg_per_ml');
    END IF;
  END IF;
  IF COALESCE(p_payload->>'expired_on','') <> '' THEN
    BEGIN
      v_day := (p_payload->>'expired_on')::date;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_date', 'field', 'expired_on');
    END;
  END IF;

  UPDATE log.vials SET
    compound = v_compound,
    label = NULLIF(left(p_payload->>'label', 80), ''),
    total_mg = v_mg,
    remaining_mg = v_rem_mg,
    total_units = v_units,
    remaining_units = v_rem_units,
    concentration_mg_per_ml = v_conc,
    expired_on = v_day,
    notes = NULLIF(left(p_payload->>'notes', 2000), ''),
    -- 'opened' true starts it today; false puts it back to sealed stock.
    opened_at = CASE WHEN p_payload ? 'opened'
      THEN CASE WHEN COALESCE((p_payload->>'opened')::boolean, false) THEN COALESCE(opened_at, now()) ELSE NULL END
      ELSE opened_at END,
    started_on = CASE WHEN p_payload ? 'opened'
      THEN CASE WHEN COALESCE((p_payload->>'opened')::boolean, false)
        THEN COALESCE(started_on, (now() AT TIME ZONE log.current_tz())::date) ELSE NULL END
      ELSE started_on END
  WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'vial_update', 'id', v_id, 'compound', v_compound);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['public.log_vial_stock_for(uuid,jsonb)', 'public.log_vial_update_for(uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f);
  END LOOP;
END $$;
