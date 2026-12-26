-- CRITICAL bug found during QA (TEST-REPORT.md): unit_members_select's middle
-- clause referenced unit_members from within its own policy (the exact
-- "classic Postgres RLS self-reference trap" the Phase 1 migration's own
-- comments warned about for building_members, but this one table slipped
-- through without the same fix). Evaluating the policy for any row required
-- re-evaluating the same policy for candidate rows in the subquery, which
-- required evaluating it again, forever — Postgres detects this and raises
-- "infinite recursion detected in policy for relation unit_members" rather
-- than hanging.
--
-- This stayed hidden through every earlier phase because unit_members never
-- actually had a row in any seed migration — an EXISTS against an empty table
-- never needs the recursive expansion. It surfaces the instant any unit has a
-- real occupant, breaking member.html, wings.html, chat.html's contact lookup,
-- and anything else that reads unit_members, for every signed-in user.
--
-- Fix: same SECURITY DEFINER helper-function pattern already used everywhere
-- else in this schema for this exact problem. The function runs as its owner,
-- which is exempt from its own table's RLS, so no recursive expansion occurs.
create function public.my_unit_ids()
returns setof uuid
language sql
security definer set search_path = public
stable
as $$
    select unit_id from public.unit_members where profile_id = auth.uid();
$$;

-- Must revoke from anon explicitly, not just public — Supabase's project
-- template grants EXECUTE on every new public-schema function directly to
-- anon/authenticated/service_role at creation time, separately from the
-- ordinary PUBLIC grant, so revoking only "from public" leaves anon with
-- access.
revoke execute on function public.my_unit_ids() from public, anon;
grant execute on function public.my_unit_ids() to authenticated;

drop policy "unit_members_select" on public.unit_members;
create policy "unit_members_select" on public.unit_members for select
    using (
        profile_id = auth.uid()
        or unit_id in (select public.my_unit_ids())
        or exists (select 1 from public.units u where u.id = unit_id and public.is_building_admin(u.building_id))
    );
