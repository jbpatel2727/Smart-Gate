-- Found during the full-table audit. calls_insert didn't restrict status
-- (the client always sends 'ringing', but nothing enforced that), and
-- calls_update had no column restriction and no state machine at all — a
-- caller or callee could fabricate an entirely fake "answered" call with an
-- arbitrary duration_seconds, or rewrite caller_id/callee_id/call_type after
-- the fact. Matches the same bug class as visits (0018/0019/0024), scoped to
-- call-log integrity rather than gate access. Verified: reproduced
-- (pre-faked answered call with duration_seconds=600 rejected after the
-- fix), fixed, confirmed the real ring->answer->end flow still works.
drop policy "calls_insert" on public.calls;
create policy "calls_insert" on public.calls for insert
    with check (caller_id = auth.uid() and status = 'ringing');

create function public.enforce_call_update_scope()
returns trigger
language plpgsql
set search_path = public
as $$
begin
    if new.caller_id is distinct from old.caller_id
       or new.callee_id is distinct from old.callee_id
       or new.call_type is distinct from old.call_type
       or new.room_name is distinct from old.room_name
       or new.building_id is distinct from old.building_id
       or new.started_at is distinct from old.started_at
    then
        raise exception 'Only status/answered_at/ended_at/duration_seconds may be updated on a call';
    end if;

    if new.status is distinct from old.status then
        if not (case old.status
            when 'ringing' then new.status in ('answered', 'declined', 'missed')
            when 'answered' then new.status in ('ended')
            else false
        end) then
            raise exception 'Invalid call status transition: % -> %', old.status, new.status;
        end if;
    end if;

    return new;
end;
$$;

create trigger trg_call_update_scope
    before update on public.calls
    for each row execute function public.enforce_call_update_scope();
