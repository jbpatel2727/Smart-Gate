-- CRITICAL bug, reported directly by the user, closing a gap already flagged
-- (but not fixed) in 0019's own comment: visits_insert_guard allowed a guard
-- to insert a brand-new visit directly at status='approved' with NO real
-- gate_pass/daily_help/delivery_preapproval backing it — a resident never
-- saw or approved anything. Verified: reproduced (guard inserts an
-- 'approved' visit with gate_pass_id/daily_help_id both null).
--
-- Fix has two parts:
-- 1. visits_insert_guard now only allows status='pending'. The ONLY way to
--    create an already-approved visit is the new create_preapproved_visit()
--    function below, which verifies a real, currently-valid backing record
--    before it will insert anything. The photo is already uploaded to
--    storage at "<building_id>/<id>.jpg" using a client-generated id BEFORE
--    this function runs (the visitor-photos storage RLS policy parses the
--    visit id back out of that exact filename), so the function must accept
--    and use that same id rather than generating its own.
-- 2. A resident's own decision (pending -> approved/rejected/leave_at_gate)
--    now requires a matching visit_approvals row to already exist — closes
--    the separate gap where the status could flip with no accountability
--    record at all if the client's second write (the visit_approvals insert)
--    never happened. visitor-approve.html now inserts visit_approvals BEFORE
--    updating visits, not after.
--
-- Verified end to end: raw insert of status='approved' rejected;
-- create_preapproved_visit rejects a nonexistent gate pass; succeeds with a
-- real, valid, unused gate pass (and correctly bumps its uses_count/status);
-- a resident approving without a prior visit_approvals row is rejected; the
-- corrected insert-then-update order succeeds; guard's legitimate
-- approved->inside->exited transitions still work; first-answer-wins still
-- holds.
drop policy "visits_insert_guard" on public.visits;
create policy "visits_insert_guard" on public.visits for insert
    with check (
        created_by = auth.uid()
        and (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard')
        and status = 'pending'
    );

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

    -- A resident's decision must be backed by a visit_approvals record for
    -- THIS exact decision, by the same user performing the update — a status
    -- can no longer flip with zero accountability record behind it.
    if old.status = 'pending' and new.status in ('approved', 'rejected', 'leave_at_gate') then
        if not exists (
            select 1 from public.visit_approvals
            where visit_id = old.id and profile_id = auth.uid() and decision = new.status
        ) then
            raise exception 'A matching visit_approvals record is required for this decision';
        end if;
    end if;

    return new;
end;
$$;

-- Verifies a REAL, currently-valid standing approval exists for this exact
-- building/unit before creating an already-approved visit — the only
-- legitimate way for a visit to start as 'approved' instead of 'pending'.
-- SECURITY DEFINER so it can insert status='approved' despite
-- visits_insert_guard now only allowing 'pending' for ordinary client inserts.
create function public.create_preapproved_visit(
    p_id uuid, p_building_id uuid, p_unit_id uuid, p_gate_id uuid,
    p_visitor_phone text, p_visitor_name text, p_visit_type text, p_purpose text,
    p_people_count int, p_vehicle_number text, p_company text, p_order_id_last4 text,
    p_id_type text, p_id_last4 text, p_photo_path text,
    p_daily_help_id uuid, p_gate_pass_id uuid
)
returns uuid
language plpgsql
security definer set search_path = public
as $$
declare
    v_gate_pass record;
    v_daily_help record;
    v_delivery record;
begin
    if not (public.is_building_admin(p_building_id) or public.my_role_in_building(p_building_id) = 'guard') then
        raise exception 'Not a guard or admin of this building';
    end if;

    if p_gate_pass_id is not null then
        select * into v_gate_pass from public.gate_passes
        where id = p_gate_pass_id and building_id = p_building_id and unit_id = p_unit_id
          and status = 'active' and valid_from <= now() and valid_until >= now() and uses_count < max_uses;
        if not found then
            raise exception 'Gate pass is invalid, expired, revoked, or already used';
        end if;
        update public.gate_passes
        set uses_count = uses_count + 1,
            status = case when mode = 'one_time' or uses_count + 1 >= max_uses then 'expired' else 'active' end
        where id = p_gate_pass_id;

    elsif p_daily_help_id is not null then
        select * into v_daily_help from public.daily_help
        where id = p_daily_help_id and building_id = p_building_id and unit_id = p_unit_id and status = 'active';
        if not found then
            raise exception 'Daily help pass is invalid or blocked';
        end if;

    elsif p_company is not null then
        select * into v_delivery from public.delivery_preapprovals
        where building_id = p_building_id and unit_id = p_unit_id and company = p_company and expires_at > now()
        order by expires_at desc limit 1;
        if not found then
            raise exception 'No active delivery pre-approval for this unit/company';
        end if;

    else
        raise exception 'No standing approval reference provided';
    end if;

    insert into public.visits (
        id, building_id, unit_id, gate_id, visitor_phone, visitor_name, visit_type, purpose,
        people_count, vehicle_number, company, order_id_last4, id_type, id_last4, photo_path,
        daily_help_id, gate_pass_id, status, created_by
    ) values (
        p_id, p_building_id, p_unit_id, p_gate_id, p_visitor_phone, p_visitor_name, p_visit_type, p_purpose,
        coalesce(p_people_count, 1), p_vehicle_number, p_company, p_order_id_last4, p_id_type, p_id_last4, p_photo_path,
        p_daily_help_id, p_gate_pass_id, 'approved', auth.uid()
    );

    return p_id;
end;
$$;

revoke execute on function public.create_preapproved_visit(
    uuid, uuid, uuid, uuid, text, text, text, text, int, text, text, text, text, text, text, uuid, uuid
) from public, anon;
grant execute on function public.create_preapproved_visit(
    uuid, uuid, uuid, uuid, text, text, text, text, int, text, text, text, text, text, text, uuid, uuid
) to authenticated;
