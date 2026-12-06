-- Reconcile the live visit tables (office, home, gym) into versioned migrations
-- and update log_claim_owner so it skips log.* tables without a user_id column.

CREATE TABLE IF NOT EXISTS log.office_visits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  arrived_at timestamptz NOT NULL,
  left_at timestamptz,
  minutes integer,
  CONSTRAINT office_visits_left_after_arrive CHECK (left_at IS NULL OR left_at >= arrived_at)
);

COMMENT ON TABLE log.office_visits IS
  'JPMC Plano office visits. One open row (left_at null) at a time. Times are timestamptz; display in America/Chicago.';

CREATE UNIQUE INDEX IF NOT EXISTS office_visits_one_open
  ON log.office_visits ((true)) WHERE left_at IS NULL;

CREATE INDEX IF NOT EXISTS office_visits_arrived_at_idx
  ON log.office_visits (arrived_at DESC);

ALTER TABLE log.office_visits ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS log.home_visits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  arrived_at timestamptz NOT NULL,
  left_at timestamptz,
  minutes integer,
  CONSTRAINT home_visits_left_after_arrive CHECK (left_at IS NULL OR left_at >= arrived_at)
);

COMMENT ON TABLE log.home_visits IS
  'Coppell home visits. One open row (left_at null) at a time. Display in America/Chicago.';

CREATE UNIQUE INDEX IF NOT EXISTS home_visits_one_open
  ON log.home_visits ((true)) WHERE left_at IS NULL;

CREATE INDEX IF NOT EXISTS home_visits_arrived_at_idx
  ON log.home_visits (arrived_at DESC);

ALTER TABLE log.home_visits ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS log.gym_visits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  arrived_at timestamptz NOT NULL,
  left_at timestamptz,
  minutes integer,
  CONSTRAINT gym_visits_left_after_arrive CHECK (left_at IS NULL OR left_at >= arrived_at)
);

COMMENT ON TABLE log.gym_visits IS
  'Gym visits. One open row (left_at null) at a time. Display in America/Chicago.';

CREATE UNIQUE INDEX IF NOT EXISTS gym_visits_one_open
  ON log.gym_visits ((true)) WHERE left_at IS NULL;

CREATE INDEX IF NOT EXISTS gym_visits_arrived_at_idx
  ON log.gym_visits (arrived_at DESC);

ALTER TABLE log.gym_visits ENABLE ROW LEVEL SECURITY;

-- Keep passcode-only owner claiming, but skip owner-global tables (such as
-- office_visits, home_visits, and gym_visits) that do not have a user_id column.
CREATE OR REPLACE FUNCTION public.log_claim_owner(p_user uuid, p_email text, p_by_passcode boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE o log.owner%ROWTYPE; t text; n bigint := 0; c bigint; taken boolean;
BEGIN
  SELECT * INTO o FROM log.owner WHERE singleton FOR UPDATE;
  IF o.claimed_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'owner', o.user_id = p_user, 'claimed', false);
  END IF;
  IF NOT COALESCE(p_by_passcode, false) THEN
    RETURN jsonb_build_object('ok', true, 'owner', false, 'claimed', false);
  END IF;
  FOR t IN
    SELECT c2.relname FROM pg_class c2 JOIN pg_namespace n2 ON n2.oid = c2.relnamespace
    WHERE n2.nspname = 'log' AND c2.relkind = 'r' AND c2.relname <> 'owner'
      AND EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = c2.oid AND a.attname = 'user_id' AND NOT a.attisdropped
      )
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM log.%I WHERE user_id = $1)', t) INTO taken USING p_user;
    IF taken THEN
      RETURN jsonb_build_object('ok', false, 'error', 'account_has_data');
    END IF;
  END LOOP;
  FOR t IN
    SELECT c2.relname FROM pg_class c2 JOIN pg_namespace n2 ON n2.oid = c2.relnamespace
    WHERE n2.nspname = 'log' AND c2.relkind = 'r' AND c2.relname <> 'owner'
      AND EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = c2.oid AND a.attname = 'user_id' AND NOT a.attisdropped
      )
  LOOP
    EXECUTE format('UPDATE log.%I SET user_id = $1 WHERE user_id = $2', t) USING p_user, o.user_id;
    GET DIAGNOSTICS c = ROW_COUNT;
    n := n + c;
  END LOOP;
  UPDATE log.owner SET user_id = p_user, claimed_at = now() WHERE singleton;
  RETURN jsonb_build_object('ok', true, 'owner', true, 'claimed', true, 'rows', n);
END $$;

REVOKE ALL ON FUNCTION public.log_claim_owner(uuid, text, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_claim_owner(uuid, text, boolean) TO service_role;
