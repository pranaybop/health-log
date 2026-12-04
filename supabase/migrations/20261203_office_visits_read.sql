-- Read-only access to log.office_visits for the office-report Edge Function.
--
-- The table has no user column: Location writes the owner's office arrivals and leaves. So only
-- the owner may read it: p_user = null (the passcode or bot token, which always mean the owner)
-- or the signed-in account that owns the log. Anyone else gets null, which the function turns
-- into a 401. Nothing here writes.

CREATE OR REPLACE FUNCTION public.log_office_visits_for(p_user uuid, p_days integer DEFAULT 56)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_owner uuid;
BEGIN
  SELECT o.user_id INTO v_owner FROM log.owner o WHERE o.singleton;
  IF p_user IS NOT NULL AND p_user IS DISTINCT FROM v_owner THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object(
    'now', now(),
    'visits', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', v.id, 'arrived_at', v.arrived_at, 'left_at', v.left_at, 'minutes', v.minutes)
             ORDER BY v.arrived_at DESC)
      FROM log.office_visits v
      WHERE v.arrived_at >= now() - make_interval(days => GREATEST(1, LEAST(COALESCE(p_days, 56), 400)))
    ), '[]'::jsonb)
  );
END $$;

DO $$
BEGIN
  REVOKE ALL ON FUNCTION public.log_office_visits_for(uuid, integer) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.log_office_visits_for(uuid, integer) TO service_role;
END $$;
