-- HIGH, reported directly by the user. trg_visits_status_transition only
-- fires "before update OF status" -- it never fires on an UPDATE that leaves
-- status untouched, and even when it does fire it only validates the
-- structural status transition, never which columns a given caller may
-- touch. Verified: reproduced -- a guard rewrote visitor_name/visitor_phone/
-- unit_id on an already-'inside' visit; a resident rewrote visitor_phone on
-- their own still-'pending' visit while it was awaiting their decision.
--
-- Fix: a new unconditional BEFORE UPDATE trigger that locks every identity
-- and destination column after insert for every caller (admin excepted, per
-- the existing 0018 "admins keep full override power" design), then further
-- restricts guards to {status, gate_id, entry_by, entry_at, exit_by,
-- exit_at} and unit members to {status, responded_by, responded_at}. In both
-- restricted paths the attribution columns (responded_by/entry_by/exit_by)
-- and their timestamps are set by the trigger itself from auth.uid()/now(),
-- never trusted from client input, so a guard can no longer attribute an
-- entry to a different guard and a resident can no longer attribute a
-- decision to a different resident.
--
-- The one exception is a guard/admin recording a phone approval (0034):
-- responded_by there must legitimately be the named RESIDENT's id, not the
-- guard's own -- allowed only when a matching visit_approvals row already
-- exists with method='phone' and recorded_by = auth.uid(), which only the
-- new approve_visit_by_phone() function can ever insert.
create function public.enforce_visit_update_scope()
returns trigger
language plpgsql
set search_path = public
as $$
declare
    v_is_guard boolean;
    v_is_member boolean;
begin
    if public.is_building_admin(old.building_id) then
        return new;
    end if;

    if new.visitor_name is distinct from old.visitor_name
       or new.visitor_phone is distinct from old.visitor_phone
       or new.visit_type is distinct from old.visit_type
       or new.purpose is distinct from old.purpose
       or new.people_count is distinct from old.people_count
       or new.vehicle_number is distinct from old.vehicle_number
       or new.company is distinct from old.company
       or new.order_id_last4 is distinct from old.order_id_last4
       or new.id_type is distinct from old.id_type
       or new.id_last4 is distinct from old.id_last4
       or new.photo_path is distinct from old.photo_path
       or new.unit_id is distinct from old.unit_id
       or new.building_id is distinct from old.building_id
       or new.daily_help_id is distinct from old.daily_help_id
       or new.gate_pass_id is distinct from old.gate_pass_id
       or new.created_by is distinct from old.created_by
       or new.created_at is distinct from old.created_at
    then
        raise exception 'Visitor identity and destination fields are locked after a visit is created';
    end if;

    v_is_guard := public.my_role_in_building(old.building_id) = 'guard';

    if v_is_guard then
        if new.responded_by is distinct from old.responded_by
           or new.responded_at is distinct from old.responded_at
        then
            if not exists (
                select 1 from public.visit_approvals va
                where va.visit_id = new.id and va.method = 'phone'
                  and va.recorded_by = auth.uid()
                  and va.profile_id = new.responded_by
                  and va.decision = new.status
            ) then
                raise exception 'Guards may not set responded_by/responded_at directly';
            end if;
        end if;

        if new.status is distinct from old.status then
            if new.status = 'inside' then
                new.entry_by := auth.uid();
                new.entry_at := now();
            elsif new.status = 'exited' then
                new.exit_by := auth.uid();
                new.exit_at := now();
            end if;
        elsif new.entry_by is distinct from old.entry_by
           or new.entry_at is distinct from old.entry_at
           or new.exit_by is distinct from old.exit_by
           or new.exit_at is distinct from old.exit_at
        then
            raise exception 'Guards may only set entry/exit fields together with the matching status change';
        end if;

        return new;
    end if;

    v_is_member := old.unit_id in (select public.my_unit_ids());

    if v_is_member then
        if new.gate_id is distinct from old.gate_id
           or new.entry_by is distinct from old.entry_by
           or new.entry_at is distinct from old.entry_at
           or new.exit_by is distinct from old.exit_by
           or new.exit_at is distinct from old.exit_at
        then
            raise exception 'Residents may only update status and the response fields on a visit';
        end if;

        if new.status is distinct from old.status then
            new.responded_by := auth.uid();
            new.responded_at := now();
        elsif new.responded_by is distinct from old.responded_by
           or new.responded_at is distinct from old.responded_at
        then
            raise exception 'responded_by/responded_at can only change together with status';
        end if;

        return new;
    end if;

    raise exception 'Not authorized to update this visit';
end;
$$;

revoke execute on function public.enforce_visit_update_scope() from public, anon, authenticated;

create trigger trg_visits_update_scope
    before update on public.visits
    for each row execute function public.enforce_visit_update_scope();
