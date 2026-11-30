-- Any dose can be edited, whatever the compound (GLP-1 shots and peptides alike).
--
-- log_dose_update (20261129) kept its own list of compounds, written before semaglutide joined
-- the others, so editing a semaglutide dose answered invalid_enum. A second list is what went
-- stale, so this version has none: log.doses' doses_compound_check is the one place that says
-- which compounds exist, and an edit is accepted exactly when a new dose of that compound would
-- be. Adding a peptide later means changing that constraint (and the Edge Function's list), not
-- this function. The rest of the function is unchanged.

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
  v_constraint text;
BEGIN
  BEGIN
    v_id := (p_payload->>'id')::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
  END;

  v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
  -- Shape only (a name, not free text). Whether the compound exists is the table's call, below.
  IF v_compound !~ '^[a-z0-9][a-z0-9_-]{1,39}$' THEN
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

  BEGIN
    UPDATE log.doses SET
      compound = v_compound,
      dose_mg = v_num,
      units = v_units,
      site = v_site,
      skipped = v_bool,
      notes = NULLIF(left(p_payload->>'notes', 2000), ''),
      taken_at = COALESCE(v_at, taken_at)
    WHERE id = v_id AND user_id = log.current_user_id();
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
    IF v_constraint = 'doses_compound_check' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
    END IF;
    RAISE;
  END;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', 'id');
  END IF;

  RETURN jsonb_build_object('ok', true, 'action', 'dose_update', 'id', v_id, 'compound', v_compound,
                            'skipped', v_bool, 'site', v_site, 'dose_mg', v_num);
END $$;

-- CREATE OR REPLACE keeps the existing grants; this is here so a fresh database gets them too.
DO $$
BEGIN
  REVOKE ALL ON FUNCTION public.log_dose_update(jsonb) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.log_dose_update(jsonb) TO service_role;
END $$;
