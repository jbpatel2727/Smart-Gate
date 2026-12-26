-- audit_logs existed since 0001 but nothing ever wrote to it, and a self-service
-- INSERT policy let any authenticated user write an arbitrary row as long as
-- actor_id = themselves -- the opposite of an audit trail. This migration:
--   1. Removes that policy; only SECURITY DEFINER triggers may write now.
--   2. Explicitly blocks UPDATE/DELETE for everyone (append-only).
--   3. Fixes building_id IS NULL rows to be super-admin-only (a regular
--      building admin could previously read every platform-level row).
--   4. Adds real triggers for the events asked for: visit created / approved /
--      rejected / entry / exit, phone approvals, member role/status changes,
--      blocked list add/remove, bill + payment-confirmation status changes,
--      building settings changes, and gate-pass create/status changes.
--
-- Every trigger logs only actor, time, building, entity + entity_id, and old/
-- new STATUS -- never photo_path, visitor_phone, id_last4, or any other PII.
-- blocked_people's own name/phone/reason are deliberately never copied into
-- before/after either, even though the table itself necessarily has them.

drop policy if exists audit_logs_insert on public.audit_logs;

create policy audit_logs_no_update on public.audit_logs for update using (false);
create policy audit_logs_no_delete on public.audit_logs for delete using (false);

drop policy if exists audit_logs_select_admin on public.audit_logs;
create policy audit_logs_select_admin on public.audit_logs for select
    using (
        (building_id is null and public.is_super_admin())
        or (building_id is not null and public.is_building_admin(building_id))
    );

revoke insert, update, delete on public.audit_logs from authenticated, anon;
grant select on public.audit_logs to authenticated;

-- Central writer -- security definer so it can insert despite the policies
-- above; this is the *only* path a row can be created through from now on.
create or replace function public.write_audit_log(
    p_building_id uuid, p_actor_id uuid, p_action text, p_entity text,
    p_entity_id uuid, p_before jsonb, p_after jsonb
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
    insert into public.audit_logs (building_id, actor_id, action, entity, entity_id, before, after)
    values (p_building_id, p_actor_id, p_action, p_entity, p_entity_id, p_before, p_after);
end;
$$;
revoke all on function public.write_audit_log(uuid, uuid, text, text, uuid, jsonb, jsonb) from public;

-- ---------- visits: created / approved / rejected / leave_at_gate / entry / exit ----------
create or replace function public.audit_visits() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_action text;
begin
    if tg_op = 'INSERT' then
        perform public.write_audit_log(new.building_id, new.created_by, 'visit_created', 'visits', new.id, null, jsonb_build_object('status', new.status));
        return new;
    end if;

    if new.status is distinct from old.status then
        v_action := case new.status
            when 'approved' then 'visit_approved'
            when 'rejected' then 'visit_rejected'
            when 'leave_at_gate' then 'visit_leave_at_gate'
            when 'inside' then 'visit_entry'
            when 'exited' then 'visit_exit'
            else 'visit_status_changed'
        end;
        perform public.write_audit_log(
            new.building_id,
            coalesce(new.responded_by, new.entry_by, new.exit_by, auth.uid()),
            v_action, 'visits', new.id,
            jsonb_build_object('status', old.status), jsonb_build_object('status', new.status)
        );
    end if;
    return new;
end;
$$;
drop trigger if exists audit_visits_trigger on public.visits;
create trigger audit_visits_trigger after insert or update on public.visits
    for each row execute function public.audit_visits();

-- ---------- phone approvals (visit_approvals.method = 'phone') ----------
create or replace function public.audit_visit_approvals() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_building_id uuid;
begin
    if new.method = 'phone' then
        select building_id into v_building_id from public.visits where id = new.visit_id;
        perform public.write_audit_log(v_building_id, new.recorded_by, 'phone_approval_' || new.decision, 'visit_approvals', new.id, null, jsonb_build_object('decision', new.decision));
    end if;
    return new;
end;
$$;
drop trigger if exists audit_visit_approvals_trigger on public.visit_approvals;
create trigger audit_visit_approvals_trigger after insert on public.visit_approvals
    for each row execute function public.audit_visit_approvals();

-- ---------- building_members: role and status changes ----------
create or replace function public.audit_building_members() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if new.role is distinct from old.role or new.status is distinct from old.status then
        perform public.write_audit_log(
            new.building_id, coalesce(new.approved_by, auth.uid()), 'member_updated', 'building_members', new.id,
            jsonb_build_object('role', old.role, 'status', old.status),
            jsonb_build_object('role', new.role, 'status', new.status)
        );
    end if;
    return new;
end;
$$;
drop trigger if exists audit_building_members_trigger on public.building_members;
create trigger audit_building_members_trigger after update on public.building_members
    for each row execute function public.audit_building_members();

-- ---------- blocked list (no phone/name/reason copied -- entity_id is enough to look the row up with proper access) ----------
create or replace function public.audit_blocked_people() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if tg_op = 'INSERT' then
        perform public.write_audit_log(new.building_id, new.added_by, 'blocked_added', 'blocked_people', new.id, null, null);
    elsif tg_op = 'DELETE' then
        perform public.write_audit_log(old.building_id, auth.uid(), 'blocked_removed', 'blocked_people', old.id, null, null);
    end if;
    return coalesce(new, old);
end;
$$;
drop trigger if exists audit_blocked_people_trigger on public.blocked_people;
create trigger audit_blocked_people_trigger after insert or delete on public.blocked_people
    for each row execute function public.audit_blocked_people();

-- ---------- bills ----------
create or replace function public.audit_bills() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if tg_op = 'INSERT' then
        perform public.write_audit_log(new.building_id, new.created_by, 'bill_created', 'bills', new.id, null, jsonb_build_object('status', new.status));
    elsif new.status is distinct from old.status then
        perform public.write_audit_log(new.building_id, auth.uid(), 'bill_status_changed', 'bills', new.id, jsonb_build_object('status', old.status), jsonb_build_object('status', new.status));
    end if;
    return new;
end;
$$;
drop trigger if exists audit_bills_trigger on public.bills;
create trigger audit_bills_trigger after insert or update on public.bills
    for each row execute function public.audit_bills();

-- ---------- payment confirmation ----------
create or replace function public.audit_payments() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_building_id uuid;
begin
    if new.status is distinct from old.status then
        select building_id into v_building_id from public.bills where id = new.bill_id;
        perform public.write_audit_log(v_building_id, coalesce(new.confirmed_by, auth.uid()), 'payment_' || new.status, 'payments', new.id, jsonb_build_object('status', old.status), jsonb_build_object('status', new.status));
    end if;
    return new;
end;
$$;
drop trigger if exists audit_payments_trigger on public.payments;
create trigger audit_payments_trigger after update on public.payments
    for each row execute function public.audit_payments();

-- ---------- building settings ----------
create or replace function public.audit_buildings() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if new.name is distinct from old.name or new.type is distinct from old.type
       or new.address is distinct from old.address or new.settings is distinct from old.settings then
        perform public.write_audit_log(new.id, auth.uid(), 'building_settings_updated', 'buildings', new.id, null, null);
    end if;
    return new;
end;
$$;
drop trigger if exists audit_buildings_trigger on public.buildings;
create trigger audit_buildings_trigger after update on public.buildings
    for each row execute function public.audit_buildings();

-- ---------- gate passes ----------
create or replace function public.audit_gate_passes() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if tg_op = 'INSERT' then
        perform public.write_audit_log(new.building_id, new.created_by, 'gate_pass_created', 'gate_passes', new.id, null, jsonb_build_object('status', new.status));
    elsif new.status is distinct from old.status then
        perform public.write_audit_log(new.building_id, auth.uid(), 'gate_pass_status_changed', 'gate_passes', new.id, jsonb_build_object('status', old.status), jsonb_build_object('status', new.status));
    end if;
    return new;
end;
$$;
drop trigger if exists audit_gate_passes_trigger on public.gate_passes;
create trigger audit_gate_passes_trigger after insert or update on public.gate_passes
    for each row execute function public.audit_gate_passes();
