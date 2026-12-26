-- CRITICAL bug, reported directly by the user after reviewing earlier
-- findings: unit_members_update_self only checked (profile_id = auth.uid()),
-- with no column restriction — a resident could rewrite their own row's
-- unit_id (jumping to ANY unit in ANY building), relation (claiming 'owner'
-- instead of 'family'), or is_primary. manage-address.html is the only
-- legitimate caller and only ever sends is_primary. Verified: reproduced
-- (Tenant Mehta reassigns themselves from B-201/tenant to A-101/owner),
-- fixed below, re-verified after (escalation blocked, is_primary toggle and
-- admin edits both still work).
--
-- Same pattern as the units fix (0021): RLS can't compare OLD vs NEW column
-- values on its own, and a column-level GRANT won't work here either because
-- admins (via unit_members_write_admin) and ordinary members share the same
-- authenticated role but need different column scopes. A trigger is the only
-- tool that can apply a different rule depending on which policy actually let
-- the caller reach this row.
create function public.enforce_unit_members_self_update_scope()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
    if exists (select 1 from public.units u where u.id = old.unit_id and public.is_building_admin(u.building_id)) then
        return new;
    end if;
    if new.unit_id is distinct from old.unit_id
       or new.profile_id is distinct from old.profile_id
       or new.relation is distinct from old.relation
    then
        raise exception 'Only is_primary may be changed by the member themselves';
    end if;
    return new;
end;
$$;

create trigger trg_unit_members_self_update_scope
    before update on public.unit_members
    for each row execute function public.enforce_unit_members_self_update_scope();

revoke execute on function public.enforce_unit_members_self_update_scope() from public, anon, authenticated;
