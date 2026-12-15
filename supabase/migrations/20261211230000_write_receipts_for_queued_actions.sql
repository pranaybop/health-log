-- 2026-12-11: Make every offline-queued log safe to send twice.
--
-- The app treats a timeout as "offline", queues the save, and replays it later, even if the
-- server already stored the first try. Doses were protected by log.dose_write_receipts; the
-- other queued actions were not (real data had 5 food notes saved twice within a minute).
--
-- The app now sends a request_id with every queued action. This migration keeps one receipt
-- per (user, request_id) for those actions, so a replay returns the first result instead of
-- writing a second row.
--
-- Database only: log-write already passes the whole payload to these functions, so no Edge
-- Function deploy is needed. Old app builds send no request_id and behave as before.

CREATE TABLE IF NOT EXISTS log.write_receipts (
  user_id uuid NOT NULL,
  request_id uuid NOT NULL,
  action text NOT NULL,
  result jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, request_id)
);
ALTER TABLE log.write_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON log.write_receipts FROM PUBLIC, anon, authenticated;

-- Shared by log_write_for and log_meal_for. Returns the stored result for a replay, NULL for a
-- first try, or an invalid_id error for a malformed request_id. Takes the same per-user lock as
-- the dose receipts so a replay racing the first try waits for it.
CREATE OR REPLACE FUNCTION log.write_receipt_lookup(p_user uuid, p_payload jsonb, OUT request_key uuid, OUT stored jsonb)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_user IS NULL OR NOT (p_payload ? 'request_id') THEN RETURN; END IF;
  BEGIN
    request_key := (p_payload->>'request_id')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN
    request_key := NULL;
  END;
  IF request_key IS NULL THEN
    stored := jsonb_build_object('ok', false, 'error', 'invalid_id', 'field', 'request_id');
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_user::text, 501));
  SELECT r.result INTO stored FROM log.write_receipts r
  WHERE r.user_id = p_user AND r.request_id = request_key;
END $$;
REVOKE ALL ON FUNCTION log.write_receipt_lookup(uuid, jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.log_write_for(p_user uuid, p_action text, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  request_key uuid;
  receipt_key uuid;
  stored jsonb;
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
  ELSIF p_action IN ('weigh_in', 'food_thought', 'checkin_upsert', 'side_effect_upsert', 'earn_it', 'measurement') THEN
    SELECT l.request_key, l.stored INTO receipt_key, stored
    FROM log.write_receipt_lookup(user_id_for_write, p_payload) l;
    IF stored IS NOT NULL THEN RETURN stored; END IF;
  END IF;

  CASE p_action
    WHEN 'dose_update' THEN result := public.log_dose_update(p_payload);
    WHEN 'dose_delete' THEN RETURN public.log_dose_delete(p_payload);
    ELSE result := public.log_write(p_action, p_payload);
  END CASE;
  IF receipt_key IS NOT NULL AND result->>'ok' = 'true' THEN
    INSERT INTO log.write_receipts (user_id, request_id, action, result)
    VALUES (user_id_for_write, receipt_key, p_action, result);
  END IF;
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

-- Meals go through their own RPC. Keep its body untouched under a new name and put the
-- receipt check in a thin wrapper with the old name, which log-write already calls.
DO $$
BEGIN
  IF to_regprocedure('public.log_meal_insert_for(uuid, jsonb)') IS NULL THEN
    ALTER FUNCTION public.log_meal_for(uuid, jsonb) RENAME TO log_meal_insert_for;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.log_meal_insert_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_meal_insert_for(uuid, jsonb) TO service_role;

CREATE OR REPLACE FUNCTION public.log_meal_for(p_user uuid, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  user_id_for_write uuid;
  receipt_key uuid;
  stored jsonb;
  result jsonb;
BEGIN
  PERFORM public.log_as(p_user);
  user_id_for_write := log.current_user_id();
  SELECT l.request_key, l.stored INTO receipt_key, stored
  FROM log.write_receipt_lookup(user_id_for_write, p_payload) l;
  IF stored IS NOT NULL THEN RETURN stored; END IF;
  result := public.log_meal_insert_for(p_user, p_payload);
  IF receipt_key IS NOT NULL AND result->>'ok' = 'true' THEN
    INSERT INTO log.write_receipts (user_id, request_id, action, result)
    VALUES (user_id_for_write, receipt_key, 'meal_log', result);
  END IF;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.log_meal_for(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_meal_for(uuid, jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.log_write_for(uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_write_for(uuid, text, jsonb) TO service_role;
