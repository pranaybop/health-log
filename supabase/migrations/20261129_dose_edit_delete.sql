-- Editing and deleting a logged dose.
--
-- The app opens a dose from Dosing history, changes it, or removes one that was logged by
-- mistake. Both go through log_write_for like every other write; log_write itself is left
-- alone, so the existing actions keep the code they have.
--
-- A row is only touched when it belongs to the caller: id AND user_id = log.current_user_id().
-- An unknown id, or one that belongs to someone else, answers not_found.

CREATE OR REPLACE FUNCTION public.log_dose_update(p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
  v_compound text;
  v_sites text[] := ARRAY['Abd LR','Abd LL','Abd UR','Abd UL','Love L','Love R'];
  v_bool boolean;
  v_num numeric;
  v_units numeric;
  v_site text;
  v_at timestamptz;
BEGIN
  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
  IF v_compound NOT IN ('tirzepatide','retatrutide','tesamorelin') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
  END IF;

  v_bool := COALESCE((p_payload->>'skipped')::boolean, false);

  v_num := NULL;
  IF COALESCE(p_payload->>'dose_mg','') <> '' THEN
    BEGIN
      v_num := (p_payload->>'dose_mg')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'dose_mg');
    END;
    IF v_num < 0.05 OR v_num > 50 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'dose_mg');
    END IF;
  ELSIF NOT v_bool THEN
    RETURN jsonb_build_object('ok', false, 'error', 'required', 'field', 'dose_mg');
  END IF;

  v_units := NULL;
  IF COALESCE(p_payload->>'units','') <> '' THEN
    BEGIN
      v_units := (p_payload->>'units')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'units');
    END;
    IF v_units < 0 OR v_units > 1000 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'units');
    END IF;
  END IF;

  v_site := NULLIF(trim(p_payload->>'site'), '');
  IF v_site IS NOT NULL AND NOT (v_site = ANY (v_sites)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'site');
  END IF;

  IF COALESCE(p_payload->>'taken_at','') <> '' THEN
    BEGIN
      v_at := (p_payload->>'taken_at')::timestamptz;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_timestamp', 'field', 'taken_at');
    END;
    IF v_at > now() THEN
      RETURN jsonb_build_object('ok', false, 'error', 'in_future', 'field', 'taken_at');
    END IF;
  END IF;

  UPDATE log.doses SET
    compound = v_compound,
    dose_mg = v_num,
    units = v_units,
    site = v_site,
    skipped = v_bool,
    notes = NULLIF(left(p_payload->>'notes', 2000), ''),
    taken_at = COALESCE(v_at, taken_at)
  WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'dose_update', 'id', v_id, 'compound', v_compound,
                            'skipped', v_bool, 'site', v_site, 'dose_mg', v_num);
END $$;

CREATE OR REPLACE FUNCTION public.log_dose_delete(p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_id uuid;
BEGIN
  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  DELETE FROM log.doses WHERE id = v_id AND user_id = log.current_user_id();
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'dose_delete', 'id', v_id);
END $$;

-- The two new actions, then everything else as before.
CREATE OR REPLACE FUNCTION public.log_write_for(p_user uuid, p_action text, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM public.log_as(p_user);
  CASE p_action
    WHEN 'dose_update' THEN RETURN public.log_dose_update(p_payload);
    WHEN 'dose_delete' THEN RETURN public.log_dose_delete(p_payload);
    ELSE RETURN public.log_write(p_action, p_payload);
  END CASE;
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['public.log_dose_update(jsonb)', 'public.log_dose_delete(jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f);
  END LOOP;
END $$;
