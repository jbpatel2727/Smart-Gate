-- HIGH, missing feature reported directly by the user. guard-entry.html
-- already has a "Call Resident" button (a plain tel: link) for when a
-- visitor needs verbal approval, but once the guard gets that verbal
-- approval there was no way to record it -- the guard had to just wait for
-- the resident to also act inside the app, or the visit sat pending forever.
--
-- Fix: a server function only a guard or admin of the visit's building may
-- call. It requires the NAME of an approved member of that unit and refuses
-- to proceed unless that name resolves to a real approved building_members
-- row for that exact unit -- never a free-text approval with no named
-- person behind it. The resolved member's own profile_id is recorded as
-- visits.responded_by (consistent with every other approval path -- that
-- column always means "who approved this"), while visit_approvals.recorded_by
-- records the guard/admin who actually took the call, and method='phone'
-- distinguishes it from an in-app decision everywhere it's read.
--
-- SECURITY DEFINER so it can perform the same two writes (visit_approvals
-- insert, then visits update) that the in-app flow performs client-side --
-- it bypasses RLS internally exactly like create_preapproved_visit() --
-- but the BEFORE UPDATE trigger from 0033 still fires regardless, which is
-- why that trigger has an explicit allowance for this exact pattern.

alter table public.visit_approvals
    add column method text not null default 'app' check (method in ('app', 'phone')),
    add column recorded_by uuid references public.profiles(id),
    add column approver_name text;

create or replace function public.enforce_visit_status_transition()
returns trigger
language plpgsql
set search_path = public
as $$
begin
    if new.status = old.status then
        return new;
    end if;

    if not (case old.status
        when 'pending' then new.status in ('approved', 'rejected', 'leave_at_gate', 'expired')
        when 'approved' then new.status in ('inside', 'expired')
        when 'leave_at_gate' then new.status in ('exited')
        when 'inside' then new.status in ('exited')
        else false
    end) then
        raise exception 'Invalid visit status transition: % -> %', old.status, new.status;
    end if;

    if old.status = 'pending' and new.status in ('approved', 'rejected', 'leave_at_gate') then
        if not exists (
            select 1 from public.visit_approvals
            where visit_id = old.id and decision = new.status
              and (
                  (method = 'app' and profile_id = auth.uid())
                  or (method = 'phone' and recorded_by = auth.uid())
              )
        ) then
            raise exception 'A matching visit_approvals record is required for this decision';
        end if;
    end if;

    return new;
end;
$$;

-- Resolves p_approver_name against the unit's actual approved members,
-- records the phone decision, and applies it -- the only way a visit can
-- move pending -> approved/rejected/leave_at_gate without the resident
-- themselves acting in the app.
create function public.approve_visit_by_phone(
    p_visit_id uuid, p_decision text, p_approver_name text
)
returns void
language plpgsql
security definer set search_path = public
as $$
declare
    v_visit record;
    v_approver_id uuid;
    v_approver_full_name text;
begin
    if p_decision not in ('approved', 'rejected', 'leave_at_gate') then
        raise exception 'Invalid decision: %', p_decision;
    end if;

    if p_approver_name is null or btrim(p_approver_name) = '' then
        raise exception 'An approver name is required for a phone approval';
    end if;

    select * into v_visit from public.visits where id = p_visit_id for update;
    if not found then
        raise exception 'Visit not found';
    end if;

    if not (public.is_building_admin(v_visit.building_id) or public.my_role_in_building(v_visit.building_id) = 'guard') then
        raise exception 'Only a guard or admin of this building may record a phone approval';
    end if;

    select um.profile_id, p.full_name into v_approver_id, v_approver_full_name
    from public.unit_members um
    join public.profiles p on p.id = um.profile_id
    join public.building_members bm
        on bm.building_id = v_visit.building_id and bm.profile_id = um.profile_id and bm.status = 'approved'
    where um.unit_id = v_visit.unit_id
      and lower(btrim(p.full_name)) = lower(btrim(p_approver_name))
    limit 1;

    if v_approver_id is null then
        raise exception 'No approved member of this unit matches the name "%"', p_approver_name;
    end if;

    insert into public.visit_approvals (visit_id, profile_id, decision, method, recorded_by, approver_name)
    values (p_visit_id, v_approver_id, p_decision, 'phone', auth.uid(), v_approver_full_name);

    update public.visits
    set status = p_decision, responded_by = v_approver_id, responded_at = now()
    where id = p_visit_id;
end;
$$;

revoke execute on function public.approve_visit_by_phone(uuid, text, text) from public, anon;
grant execute on function public.approve_visit_by_phone(uuid, text, text) to authenticated;
