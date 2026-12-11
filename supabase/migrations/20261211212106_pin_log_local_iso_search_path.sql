-- Pin public.log_local_iso's search_path (Supabase advisor: function_search_path_mutable).
-- log_dashboard_payload uses it to send dose-plan times in the user's time zone. It was created
-- on the live database outside the repo, so this file also records it. The body is unchanged and
-- only calls pg_catalog functions, which stay visible with an empty search_path.
CREATE OR REPLACE FUNCTION public.log_local_iso(ts timestamp with time zone, tz text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path = ''
AS $function$
  select case when ts is null then null else
    to_char(ts at time zone tz, 'YYYY-MM-DD"T"HH24:MI:SS')
    || case when s.sec < 0 then '-' else '+' end
    || lpad(((abs(s.sec)/3600))::text, 2, '0')
    || ':' || lpad((((abs(s.sec)%3600)/60))::text, 2, '0')
  end
  from (select extract(epoch from ((ts at time zone tz) - (ts at time zone 'UTC')))::int as sec) s
$function$;
