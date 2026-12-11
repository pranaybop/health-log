-- The dose_plan wrapper public.log_dashboard_payload() was recreated outside migrations,
-- so it picked up the default EXECUTE for PUBLIC, anon and authenticated. With no
-- log.user_id set, log.current_user_id() falls back to the owner, so
-- POST /rest/v1/rpc/log_dashboard_payload returned the owner's whole dashboard to anyone
-- holding the publishable key. Edge Functions reach it only through
-- log_dashboard_payload_for (SECURITY DEFINER, owner postgres), which is unaffected.
-- Applied to production on 2026-12-11.
revoke execute on function public.log_dashboard_payload() from public, anon, authenticated;
grant execute on function public.log_dashboard_payload() to service_role;
