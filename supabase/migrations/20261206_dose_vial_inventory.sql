-- Only doses created after activation get a ledger entry. Existing inventory is the opening balance.
CREATE TABLE log.dose_vial_usage (
  dose_id uuid PRIMARY KEY REFERENCES log.doses(id) ON DELETE CASCADE,
  vial_id uuid REFERENCES log.vials(id) ON DELETE SET NULL,
  mg numeric,
  units numeric
);
CREATE INDEX dose_vial_usage_vial_idx ON log.dose_vial_usage(vial_id) WHERE vial_id IS NOT NULL;

-- A lost HTTP response can replay after the user has even deleted the original dose.
CREATE TABLE log.dose_write_receipts (
  user_id uuid NOT NULL,
  request_id uuid NOT NULL,
  result jsonb NOT NULL,
  PRIMARY KEY (user_id, request_id)
);
ALTER TABLE log.dose_vial_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE log.dose_write_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON log.dose_vial_usage, log.dose_write_receipts FROM PUBLIC, anon, authenticated;

CREATE FUNCTION log.account_dose_vial() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  previous log.dose_vial_usage%ROWTYPE;
  selected_id uuid;
  draw_mg numeric;
  draw_units numeric;
  day_taken date;
  owner_id uuid;
  local_zone text;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.user_id <> OLD.user_id THEN RETURN NEW; END IF; -- Account claims transfer stock separately.
    IF (NEW.compound, NEW.dose_mg, NEW.units, NEW.skipped, NEW.taken_at) IS NOT DISTINCT FROM
       (OLD.compound, OLD.dose_mg, OLD.units, OLD.skipped, OLD.taken_at) THEN RETURN NEW; END IF;
  END IF;
  owner_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.user_id ELSE NEW.user_id END;
  PERFORM pg_advisory_xact_lock(hashtextextended(owner_id::text, 501));
  IF TG_OP <> 'INSERT' THEN
    SELECT * INTO previous FROM log.dose_vial_usage WHERE dose_id = OLD.id;
    IF NOT FOUND THEN
      -- A historical edit cannot reliably identify which vial was used.
      IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
      IF NOT (OLD.skipped IS TRUE AND NEW.skipped IS NOT TRUE) THEN RETURN NEW; END IF;
    ELSIF TG_OP = 'UPDATE' AND previous.vial_id IS NULL AND
          (previous.mg IS NOT NULL OR previous.units IS NOT NULL) AND
          NEW.compound IS NOT DISTINCT FROM OLD.compound AND NEW.skipped IS NOT TRUE THEN
      RETURN NEW; -- The original vial was manually removed.
    END IF;
    IF previous.vial_id IS NOT NULL THEN
      UPDATE log.vials SET
        remaining_mg = CASE WHEN previous.mg IS NULL OR remaining_mg IS NULL THEN remaining_mg
                            ELSE least(total_mg, remaining_mg + previous.mg) END,
        remaining_units = CASE WHEN previous.units IS NULL OR remaining_units IS NULL THEN remaining_units
                               ELSE least(total_units, remaining_units + previous.units) END
      WHERE id = previous.vial_id AND user_id = owner_id;
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  END IF;

  IF NEW.skipped IS NOT TRUE AND NEW.taken_at IS NOT NULL AND
     (NEW.dose_mg > 0 OR NEW.units > 0) THEN
    local_zone := coalesce((SELECT time_zone FROM log.profile WHERE user_id = owner_id), 'America/Chicago');
    day_taken := (NEW.taken_at AT TIME ZONE local_zone)::date;

    SELECT v.id, debit.mg, debit.units INTO selected_id, draw_mg, draw_units
    FROM log.vials v
    CROSS JOIN LATERAL (SELECT coalesce(v.remaining_mg, v.total_mg) AS mg,
                               coalesce(v.remaining_units, v.total_units) AS units,
                               coalesce(nullif(v.concentration_mg_per_ml,0) / 100,
                                        v.total_mg / nullif(v.total_units,0)) AS mg_per_unit) stock
    CROSS JOIN LATERAL (SELECT
      CASE WHEN stock.mg IS NOT NULL THEN coalesce(nullif(NEW.dose_mg,0), NEW.units * stock.mg_per_unit) END AS mg,
      CASE WHEN stock.units IS NOT NULL THEN coalesce(nullif(NEW.units,0), NEW.dose_mg / nullif(stock.mg_per_unit,0)) END AS units
    ) debit
    WHERE v.user_id = owner_id AND v.compound = NEW.compound
      AND (v.expired_on IS NULL OR v.expired_on >= day_taken)
      AND coalesce(v.started_on, (v.opened_at AT TIME ZONE local_zone)::date,
                   (v.created_at AT TIME ZONE local_zone)::date) <= day_taken
      AND (stock.mg IS NOT NULL OR stock.units IS NOT NULL)
      AND (stock.mg IS NULL OR (debit.mg > 0 AND stock.mg >= debit.mg))
      AND (stock.units IS NULL OR (debit.units > 0 AND stock.units >= debit.units))
    ORDER BY (v.id IS NOT DISTINCT FROM previous.vial_id) DESC,
             (v.opened_at IS NOT NULL OR v.started_on IS NOT NULL) DESC,
             v.started_on NULLS LAST, v.opened_at NULLS LAST, v.expired_on NULLS LAST, v.created_at, v.id
    LIMIT 1 FOR UPDATE OF v;

    IF selected_id IS NOT NULL THEN
      UPDATE log.vials SET
        started_on = coalesce(started_on, day_taken),
        opened_at = coalesce(opened_at, NEW.taken_at),
        remaining_mg = coalesce(remaining_mg, total_mg) - draw_mg,
        remaining_units = coalesce(remaining_units, total_units) - draw_units
      WHERE id = selected_id AND user_id = owner_id;
    END IF;
  END IF;
  INSERT INTO log.dose_vial_usage(dose_id, vial_id, mg, units)
    VALUES (NEW.id, selected_id, draw_mg, draw_units)
    ON CONFLICT (dose_id) DO UPDATE SET vial_id = excluded.vial_id, mg = excluded.mg, units = excluded.units;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION log.account_dose_vial() FROM PUBLIC, anon, authenticated;

-- AFTER avoids debiting an INSERT that becomes ON CONFLICT DO NOTHING. Restore before FK cascade on DELETE.
CREATE TRIGGER dose_vial_write AFTER INSERT OR UPDATE OF compound, dose_mg, units, taken_at, skipped ON log.doses
FOR EACH ROW EXECUTE FUNCTION log.account_dose_vial();
CREATE TRIGGER dose_vial_delete BEFORE DELETE ON log.doses
FOR EACH ROW EXECUTE FUNCTION log.account_dose_vial();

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
