-- member.html's "Society Directory" is building-wide (it has Block A/B/C/D
-- filter tabs and is reachable from every resident's dashboard), but
-- unit_members_select only ever allowed a caller to see their OWN unit's
-- row (via my_unit_ids()) or any unit if they're a building admin. A plain
-- owner/tenant therefore saw only themselves in the directory, no matter
-- which block tab they picked -- confirmed in smartgate-qa-test: Owner Shah
-- (A-101) could not see Tenant Mehta (B-201) despite both being approved
-- members of the same building.
drop policy if exists unit_members_select on public.unit_members;
create policy unit_members_select on public.unit_members for select
using (
    unit_id in (select my_unit_ids())
    or exists (
        select 1 from public.units u
        where u.id = unit_members.unit_id and u.building_id in (select my_building_ids())
    )
    or exists (
        select 1 from public.units u
        where u.id = unit_members.unit_id and is_building_admin(u.building_id)
    )
);
