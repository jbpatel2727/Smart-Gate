-- 0048's audit_visits() used coalesce(new.responded_by, new.entry_by, new.exit_by, auth.uid())
-- to pick the actor for every status-change event -- but responded_by stays
-- set on the row forever once an owner approves it, so by the time the guard
-- allows entry or marks exit, the coalesce still finds responded_by first and
-- wrongly blames the event on the owner instead of the guard who actually did
-- it. Confirmed in smartgate-qa-test: a visit's audit trail showed Owner Shah
-- as the actor for both "visit_entry" and "visit_exit", which the guard
-- performed. Fix: pick the actor column that matches the specific status
-- being transitioned to, not a blind first-non-null coalesce.
create or replace function public.audit_visits() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_action text; v_actor uuid;
begin
    if tg_op = 'INSERT' then
        perform public.write_audit_log(new.building_id, new.created_by, 'visit_created', 'visits', new.id, null, jsonb_build_object('status', new.status));
        return new;
    end if;

    if new.status is distinct from old.status then
        case new.status
            when 'approved' then v_action := 'visit_approved'; v_actor := new.responded_by;
            when 'rejected' then v_action := 'visit_rejected'; v_actor := new.responded_by;
            when 'leave_at_gate' then v_action := 'visit_leave_at_gate'; v_actor := new.responded_by;
            when 'inside' then v_action := 'visit_entry'; v_actor := new.entry_by;
            when 'exited' then v_action := 'visit_exit'; v_actor := new.exit_by;
            else v_action := 'visit_status_changed'; v_actor := auth.uid();
        end case;
        v_actor := coalesce(v_actor, auth.uid());
        perform public.write_audit_log(
            new.building_id, v_actor, v_action, 'visits', new.id,
            jsonb_build_object('status', old.status), jsonb_build_object('status', new.status)
        );
    end if;
    return new;
end;
$$;
