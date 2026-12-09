-- Resolve the authenticated owner for passcode-mode medication writes.
CREATE OR REPLACE FUNCTION public.log_write_for(p_user uuid, p_action text, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  request_key uuid;
  user_id_for_write uuid;
  result jsonb;
  inventory_status text;
BEGIN
  PERFORM public.log_as(p_user);
  -- The Edge Function passes NULL for the original passcode log.
  user_id_for_write := log.current_user_id();
  IF p_action = 'dose_log' AND p_payload ? 'request_id' THEN
    BEGIN
      request_key := (p_payload->>'request_id')::uuid;
      IF request_key IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'request_id');
      END IF;
    EXCEPTION WHEN invalid_text_representation THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'request_id');
    END;
    PERFORM pg_advisory_xact_lock(hashtextextended(user_id_for_write::text, 501));
    SELECT r.result INTO result FROM log.dose_write_receipts r
    WHERE r.user_id = user_id_for_write AND r.request_id = request_key;
    IF FOUND THEN RETURN result; END IF;
  END IF;

  CASE p_action
    WHEN 'dose_update' THEN result := public.log_dose_update(p_payload);
    WHEN 'dose_delete' THEN RETURN public.log_dose_delete(p_payload);
    ELSE result := public.log_write(p_action, p_payload);
  END CASE;
  IF p_action IN ('dose_log','dose_update') AND result->>'ok' = 'true' THEN
    SELECT CASE WHEN u.vial_id IS NULL THEN 'unassigned' ELSE 'updated' END INTO inventory_status
    FROM log.dose_vial_usage u JOIN log.doses d ON d.id = u.dose_id
    WHERE d.id = (result->>'id')::uuid AND d.user_id = user_id_for_write AND d.skipped IS NOT TRUE;
    IF inventory_status IS NOT NULL THEN
      result := result || jsonb_build_object('vial_inventory', inventory_status);
    END IF;
    IF request_key IS NOT NULL THEN
      INSERT INTO log.dose_write_receipts VALUES (user_id_for_write, request_key, result);
    END IF;
  END IF;
  RETURN result;
END $$;
