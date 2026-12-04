-- Gym visits in the same owner-only, read-only report as office and home visits.
--
-- log.gym_visits has the same shape and is written by Location (arrive-gym opens a row, leave-gym
-- closes it). No user column, so only the owner may read it. Nothing here writes.

CREATE OR REPLACE FUNCTION public.log_office_visits_for(p_user uuid, p_days integer DEFAULT 56)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_owner uuid;
  v_since timestamptz := now() - make_interval(days => GREATEST(1, LEAST(COALESCE(p_days, 56), 400)));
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
      WHERE v.arrived_at >= v_since OR v.left_at IS NULL
    ), '[]'::jsonb),
    'home_visits', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', h.id, 'arrived_at', h.arrived_at, 'left_at', h.left_at, 'minutes', h.minutes)
             ORDER BY h.arrived_at DESC)
      FROM log.home_visits h
      WHERE h.arrived_at >= v_since OR h.left_at IS NULL
    ), '[]'::jsonb),
    'gym_visits', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', g.id, 'arrived_at', g.arrived_at, 'left_at', g.left_at, 'minutes', g.minutes)
             ORDER BY g.arrived_at DESC)
      FROM log.gym_visits g
      WHERE g.arrived_at >= v_since OR g.left_at IS NULL
    ), '[]'::jsonb)
  );
END $$;

DO $$
BEGIN
  REVOKE ALL ON FUNCTION public.log_office_visits_for(uuid, integer) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.log_office_visits_for(uuid, integer) TO service_role;
END $$;
