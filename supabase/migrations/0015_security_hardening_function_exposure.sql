-- Found by Supabase's security linter during the QA pass (TEST-REPORT.md):
-- 1. Three trigger functions didn't pin search_path, unlike every other function
--    in this schema — a latent hijack vector if a role could ever create
--    same-named objects earlier in its search_path.
-- 2. Six functions (4 read-only RLS helpers + 2 trigger-only functions) were
--    directly callable via PostgREST RPC by anon/authenticated. The trigger
--    functions (handle_new_user, auto_create_vendor_gate_pass) have no business
--    being called directly — triggers fire regardless of EXECUTE grants, so
--    revoking this breaks nothing. The 4 helpers must stay executable by
--    `authenticated` (every RLS policy in this schema calls them), but `anon`
--    (unauthenticated) has no legitimate reason to call them directly.
--
-- Note: Postgres auto-grants EXECUTE to the PUBLIC pseudo-role at function
-- creation time, and both `anon` and `authenticated` are implicitly members of
-- PUBLIC — so the revoke must target PUBLIC itself, then re-grant to
-- `authenticated` only where RLS actually needs it.

alter function public.enforce_visit_status_transition() set search_path = public;
alter function public.enforce_service_request_transition() set search_path = public;
alter function public.enforce_event_seat_limit() set search_path = public;

revoke execute on function public.handle_new_user() from public;
revoke execute on function public.auto_create_vendor_gate_pass() from public;

revoke execute on function public.is_super_admin() from public;
revoke execute on function public.my_building_ids() from public;
revoke execute on function public.my_role_in_building(uuid) from public;
revoke execute on function public.is_building_admin(uuid) from public;

grant execute on function public.is_super_admin() to authenticated;
grant execute on function public.my_building_ids() to authenticated;
grant execute on function public.my_role_in_building(uuid) to authenticated;
grant execute on function public.is_building_admin(uuid) to authenticated;
