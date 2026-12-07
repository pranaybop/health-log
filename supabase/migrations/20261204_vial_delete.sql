-- Deleting one or more vials (individual delete from Edit vial, or bulk delete from Sealed/Finished lists).
--
-- Standalone *_for entry point (like log_vial_stock_for and log_vial_update_for) so log_write
-- and log_write_for do not change. Every delete scopes to user_id = log.current_user_id().

CREATE OR REPLACE FUNCTION public.log_vial_delete_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_ids uuid[] := ARRAY[]::uuid[];
  v_deleted uuid[];
  v_elem text;
  v_id uuid;
  v_field text := 'id';
BEGIN
  PERFORM public.log_as(p_user);

  IF p_payload ? 'ids' THEN
    v_field := 'ids';
    IF jsonb_typeof(p_payload->'ids') <> 'array' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_list', 'field', 'ids');
    END IF;
    IF jsonb_array_length(p_payload->'ids') < 1 OR jsonb_array_length(p_payload->'ids') > 50 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'out_of_range', 'field', 'ids');
    END IF;
    FOR v_elem IN SELECT jsonb_array_elements_text(p_payload->'ids') LOOP
      BEGIN
        v_id := v_elem::uuid;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'ids');
      END;
      v_ids := array_append(v_ids, v_id);
    END LOOP;
  ELSE
    BEGIN
      v_id := (p_payload->>'id')::uuid;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
    END;
    IF v_id IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'id');
    END IF;
    v_ids := ARRAY[v_id];
  END IF;

  WITH del AS (
    DELETE FROM log.vials
    WHERE id = ANY (v_ids) AND user_id = log.current_user_id()
    RETURNING id
  )
  SELECT array_agg(id) INTO v_deleted FROM del;

  IF v_deleted IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_found', 'field', v_field);
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'action', 'vial_delete',
    'id', v_deleted[1],
    'ids', to_jsonb(v_deleted),
    'count', array_length(v_deleted, 1)
  );
END $$;

REVOKE ALL ON FUNCTION public.log_vial_delete_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_vial_delete_for(uuid, jsonb) TO service_role;
