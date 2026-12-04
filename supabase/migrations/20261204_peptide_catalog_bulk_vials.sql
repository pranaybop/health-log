-- More peptide options + bulk vial stock.
--
-- 1. One shared compound list (public.log_compounds) replaces the four-name lists that were
--    copied into log_write, log_regimen_set_for, log_vial_stock_for, and log_vial_update_for,
--    and the doses/regimen CHECK constraints. dose_plan stays GLP-1 only.
-- 2. vial_stock takes an optional "count" (1-50) and inserts that many identical sealed vials
--    in one statement, so "Add 10 vials" is one request and all-or-nothing.

CREATE OR REPLACE FUNCTION public.log_compounds() RETURNS text[]
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT ARRAY[
    'tirzepatide','retatrutide','semaglutide','cagrilintide','mazdutide','survodutide',
    'tesamorelin','ipamorelin','cjc-1295','sermorelin',
    'bpc-157','tb-500','ghk-cu',
    'mots-c','nad','aod-9604','pt-141','selank','semax','kisspeptin'
  ]::text[]
$$;
REVOKE ALL ON FUNCTION public.log_compounds() FROM PUBLIC, anon, authenticated;

ALTER TABLE log.doses DROP CONSTRAINT IF EXISTS doses_compound_check;
ALTER TABLE log.doses ADD CONSTRAINT doses_compound_check
  CHECK (compound IS NULL OR compound = ANY (public.log_compounds()));

ALTER TABLE log.regimen DROP CONSTRAINT IF EXISTS regimen_compound_check;
ALTER TABLE log.regimen ADD CONSTRAINT regimen_compound_check
  CHECK (compound = ANY (public.log_compounds()));

-- Swap the copied list for the shared one in place, keeping each function body otherwise unchanged.
DO $$
DECLARE
  f text;
  def text;
  n int;
BEGIN
  FOREACH f IN ARRAY ARRAY['public.log_write(text,jsonb)', 'public.log_regimen_set_for(uuid,jsonb)', 'public.log_vial_update_for(uuid,jsonb)'] LOOP
    def := pg_get_functiondef(f::regprocedure);
    n := (length(def) - length(replace(def, $q$NOT IN ('tirzepatide','retatrutide','semaglutide','tesamorelin')$q$, ''))) /
         length($q$NOT IN ('tirzepatide','retatrutide','semaglutide','tesamorelin')$q$);
    IF n = 0 THEN
      RAISE EXCEPTION 'compound list not found in %', f;
    END IF;
    def := replace(def, $q$NOT IN ('tirzepatide','retatrutide','semaglutide','tesamorelin')$q$,
                        $q$<> ALL (public.log_compounds())$q$);
    EXECUTE def;
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.log_vial_stock_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_ids uuid[];
  v_compound text;
  v_mg numeric;
  v_units numeric;
  v_conc numeric;
  v_day date;
  v_count int := 1;
BEGIN
  PERFORM public.log_as(p_user);

  v_compound := lower(trim(COALESCE(p_payload->>'compound','')));
  IF v_compound <> ALL (public.log_compounds()) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_enum', 'field', 'compound');
  END IF;

  IF COALESCE(p_payload->>'count','') <> '' THEN
    BEGIN
      v_count := (p_payload->>'count')::int;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_number', 'field', 'count');
    END;
    IF v_count < 1 OR v_count > 50 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'count');
    END IF;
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

  -- No started_on and no opened_at: these vials are still sealed.
  WITH ins AS (
    INSERT INTO log.vials (
      compound, label, total_mg, remaining_mg, total_units, remaining_units,
      concentration_mg_per_ml, expired_on, notes, logged_by
    )
    SELECT
      v_compound,
      NULLIF(left(trim(COALESCE(p_payload->>'label','')), 80), ''),
      v_mg, v_mg, v_units, v_units,
      v_conc, v_day,
      NULLIF(left(p_payload->>'notes', 2000), ''),
      'log-app'
    FROM generate_series(1, v_count)
    RETURNING id
  )
  SELECT array_agg(id) INTO v_ids FROM ins;

  RETURN jsonb_build_object('ok', true, 'action', 'vial_stock', 'id', v_ids[1], 'ids', to_jsonb(v_ids),
                            'count', v_count, 'compound', v_compound);
END $$;

REVOKE ALL ON FUNCTION public.log_vial_stock_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_vial_stock_for(uuid, jsonb) TO service_role;
