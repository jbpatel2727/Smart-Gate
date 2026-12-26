-- The visitor-photo retention job (cleanup-visitor-photos edge function) runs
-- as the service role, which enforce_visit_update_scope() (0033) doesn't
-- recognize as a building admin (auth.uid() is null for service-role calls),
-- so its UPDATE ... SET photo_path = null was rejected with "Visitor identity
-- and destination fields are locked after a visit is created" -- confirmed in
-- smartgate-qa-test: the job's own debug output showed the Storage API
-- deletion succeeding while the matching visits.update() call failed with
-- that exact error, leaving the row pointing at a now-deleted file forever.
--
-- Fix: the lock still blocks setting photo_path to any OTHER value (no one
-- can swap in a different photo / tamper with evidence), but specifically
-- permits clearing it to null -- that can only ever remove evidence, never
-- fabricate it, and matches what the retention job needs to do after it has
-- already deleted the underlying file.
create or replace function public.enforce_visit_update_scope()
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
       or (new.photo_path is distinct from old.photo_path and new.photo_path is not null)
       or new.unit_id is distinct from old.unit_id
       or new.building_id is distinct from old.building_id
       or new.daily_help_id is distinct from old.daily_help_id
       or new.gate_pass_id is distinct from old.gate_pass_id
       or new.created_by is distinct from old.created_by
       or new.created_at is distinct from old.created_at
    then
        raise exception 'Visitor identity and destination fields are locked after a visit is created';
    end if;

    -- Retention wipe: photo_path -> null and nothing else changed. Allowed for
    -- any caller (including the service-role retention job, which has no
    -- building role at all) since it can only ever remove evidence.
    if new.photo_path is null and old.photo_path is not null
       and new.status is not distinct from old.status
       and new.responded_by is not distinct from old.responded_by
       and new.responded_at is not distinct from old.responded_at
       and new.entry_by is not distinct from old.entry_by
       and new.entry_at is not distinct from old.entry_at
       and new.exit_by is not distinct from old.exit_by
       and new.exit_at is not distinct from old.exit_at
       and new.gate_id is not distinct from old.gate_id
    then
        return new;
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
