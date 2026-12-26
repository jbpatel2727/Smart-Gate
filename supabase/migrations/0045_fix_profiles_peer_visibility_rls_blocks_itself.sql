-- 0004's profiles_select_building_peers policy has never actually worked for
-- any non-admin caller, since the day it was written. Its USING clause does a
-- raw correlated subquery joining building_members to itself (bm1/bm2) -- but
-- that subquery runs as the CALLING role, so it is itself subject to
-- building_members' own RLS (building_members_select_self: profile_id =
-- auth.uid() only; building_members_select_admin: admins only). A regular
-- member can therefore only ever see their OWN building_members row in that
-- join, so bm2 (the OTHER person's row) is invisible to them and the EXISTS
-- always evaluates false for anyone but themselves -- confirmed directly in
-- smartgate-qa-test: Owner Shah could not see Tenant Mehta's profile despite
-- both being approved members of the same building. This is exactly why
-- every other helper in this codebase that needs to check membership
-- (my_unit_ids, my_building_ids, is_building_admin) is marked `security
-- definer` -- this policy was the one place that pattern was missed.
create or replace function public.is_building_peer(p_other_profile_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select exists (
        select 1 from public.building_members bm1
        join public.building_members bm2 on bm1.building_id = bm2.building_id
        where bm1.profile_id = auth.uid() and bm1.status = 'approved'
          and bm2.profile_id = p_other_profile_id and bm2.status = 'approved'
    );
$$;

revoke all on function public.is_building_peer(uuid) from public;
grant execute on function public.is_building_peer(uuid) to authenticated;

drop policy if exists "profiles_select_building_peers" on public.profiles;
create policy "profiles_select_building_peers" on public.profiles for select
    using (public.is_building_peer(profiles.id));
