-- Recovers QA's real historical migration "0016_security_hardening_revoke_from_public"
-- (version 20261219132751), applied directly in QA's early history with no
-- corresponding local file ever written for it -- found via this project's
-- Postgres query logs (not memory), which still held the exact original
-- statement text. Content below is copied verbatim from that log entry.
--
-- Added here under its own number rather than renumbering 0016 onward,
-- since those 25 files are already applied (and recorded) against QA under
-- their current names/versions, and renumbering already-applied migrations
-- would be disruptive for no functional benefit -- this content has no
-- ordering dependency on anything between the original 0015 and today; it
-- only revokes/grants on functions that have existed since 0001. 0015 does
-- NOT already cover this -- confirmed by reading 0015's actual recorded SQL,
-- which only revokes from anon/authenticated, never from PUBLIC itself.
--
-- Original comment, verbatim:
-- Correction to 0015: Postgres auto-grants EXECUTE to the PUBLIC pseudo-role at
-- function creation time. Revoking from anon/authenticated alone did nothing,
-- because both roles are implicitly members of PUBLIC — PUBLIC's own grant was
-- still in effect underneath. Must revoke from PUBLIC explicitly, then
-- re-grant EXECUTE to `authenticated` only where RLS policies actually need it.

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
