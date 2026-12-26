-- CRITICAL bug found during QA, same root cause as 0017 (unit_members
-- recursion): units_update_member's USING/WITH CHECK queried unit_members
-- directly, and unit_members_select's admin-check clause queries units right
-- back — a 2-table RLS cycle Postgres's planner refuses to expand
-- ("infinite recursion detected in policy for relation units"). This broke
-- profile.html's occupancy-status self-edit (the ONLY legitimate use of this
-- policy) entirely for any real unit member, the moment real unit_members
-- rows exist — same masking-by-empty-seed-data story as 0017. Verified:
-- reproduced (owner toggling their own occupancy_status recurses), fixed,
-- reproduced again post-fix (same update now succeeds).
--
-- Fix: route through my_unit_ids() (already SECURITY DEFINER, already used
-- for this exact purpose in 0017) instead of a raw cross-table subquery.
drop policy "units_update_member" on public.units;
create policy "units_update_member" on public.units for update
    using (id in (select public.my_unit_ids()))
    with check (id in (select public.my_unit_ids()));

-- Second bug, found while fixing the first and the same class as 0020
-- (profiles privilege escalation): the policy placed no restriction on WHICH
-- columns a unit member may change — only occupancy_status is ever meant to
-- be self-editable (profile.html is the only caller, and only ever sends
-- that one field), but nothing stopped a unit member from also rewriting
-- their unit's building_id, block_id, kind, label, floor, or number. Unlike
-- the profiles fix, this can't be a column-level GRANT: admins and ordinary
-- unit members share the same Postgres role (authenticated), and admins
-- legitimately need to edit every column via units_write — a trigger is the
-- only way to apply a DIFFERENT column restriction depending on whether the
-- caller is reaching this row through the admin policy or the member
-- self-service policy. Verified: reproduced (owner rewrites building_id and
-- label), fixed, reproduced again post-fix (rejected), confirmed admins
-- retain full edit rights on every column.
create function public.enforce_units_member_update_scope()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
    if public.is_building_admin(old.building_id) then
        return new;
    end if;
    if new.building_id is distinct from old.building_id
       or new.block_id is distinct from old.block_id
       or new.floor is distinct from old.floor
       or new.number is distinct from old.number
       or new.kind is distinct from old.kind
       or new.label is distinct from old.label
    then
        raise exception 'Only occupancy_status may be changed by a unit member';
    end if;
    return new;
end;
$$;

create trigger trg_units_member_update_scope
    before update on public.units
    for each row execute function public.enforce_units_member_update_scope();

-- Trigger-only function, never meant to be called directly — triggers fire
-- regardless of function-level EXECUTE grants, so this breaks nothing.
revoke execute on function public.enforce_units_member_update_scope() from public, anon, authenticated;
