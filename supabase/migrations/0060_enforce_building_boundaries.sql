-- SmartGate repair 2: keep every record, chat and call inside one building.
-- Give this file the next free migration number. Safe to run more than once.

-- 1. A record's unit (and gate) must belong to the record's own building.
--    Before: a guard could create a visit for a flat in ANOTHER building, and a
--    resident could create a gate pass under another building's id.
create or replace function public.enforce_unit_in_building() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if new.unit_id is not null and not exists (
        select 1 from public.units where id = new.unit_id and building_id = new.building_id) then
        raise exception 'This unit does not belong to this building';
    end if;
    return new;
end $$;
revoke execute on function public.enforce_unit_in_building() from public, anon, authenticated;

do $$
declare t text;
begin
    for t in select c.table_name from information_schema.columns c
             join information_schema.tables b on b.table_schema = c.table_schema and b.table_name = c.table_name and b.table_type = 'BASE TABLE'
             where c.table_schema = 'public' and c.column_name in ('unit_id', 'building_id')
             group by c.table_name having count(*) = 2 loop
        execute format('drop trigger if exists trg_unit_in_building on public.%I', t);
        execute format('create trigger trg_unit_in_building before insert or update of unit_id, building_id on public.%I
                        for each row execute function public.enforce_unit_in_building()', t);
    end loop;
end $$;

-- 2. A new visit cannot arrive with answer, entry or exit details already filled in.
create or replace function public.enforce_new_visit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if new.gate_id is not null and not exists (
        select 1 from public.gates where id = new.gate_id and building_id = new.building_id) then
        raise exception 'This gate does not belong to this building';
    end if;
    if auth.uid() is not null then
        new.responded_by := null; new.responded_at := null;
        new.entry_by := null;     new.entry_at := null;
        new.exit_by := null;      new.exit_at := null;
    end if;
    return new;
end $$;
revoke execute on function public.enforce_new_visit() from public, anon, authenticated;
drop trigger if exists trg_new_visit on public.visits;
create trigger trg_new_visit before insert on public.visits
    for each row execute function public.enforce_new_visit();

-- 3. Chats and calls only between approved members of the same building. A vendor may
--    contact the office, guards, and residents whose job is assigned to them.
create or replace function public.assert_can_contact(p_building uuid, p_me uuid, p_other uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
    if not exists (select 1 from public.building_members where building_id = p_building and profile_id = p_me and status = 'approved')
       or not exists (select 1 from public.building_members where building_id = p_building and profile_id = p_other and status = 'approved') then
        raise exception 'Both people must be approved members of this building';
    end if;
    if not exists (select 1 from public.building_members where building_id = p_building and profile_id = p_me and status = 'approved' and role <> 'vendor')
       and not exists (select 1 from public.building_members where building_id = p_building and profile_id = p_other and status = 'approved' and role in ('admin', 'committee', 'guard'))
       and not exists (select 1 from public.conversations c where c.building_id = p_building
                       and ((c.member_a = p_me and c.member_b = p_other) or (c.member_a = p_other and c.member_b = p_me)))
       and not exists (select 1 from public.service_requests sr join public.vendors v on v.id = sr.vendor_id
                       where v.profile_id = p_me and sr.created_by = p_other and sr.building_id = p_building) then
        raise exception 'Vendors can contact only the office, guards and their own customers';
    end if;
end $$;
revoke execute on function public.assert_can_contact(uuid, uuid, uuid) from public, anon, authenticated;

create or replace function public.enforce_contact_scope() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if auth.uid() is null then return new; end if;
    if tg_table_name = 'conversations' then
        perform public.assert_can_contact(new.building_id, auth.uid(),
            case when new.member_a = auth.uid() then new.member_b else new.member_a end);
    elsif new.callee_id is not null then
        perform public.assert_can_contact(new.building_id, new.caller_id, new.callee_id);
    end if;
    return new;
end $$;
revoke execute on function public.enforce_contact_scope() from public, anon, authenticated;
drop trigger if exists trg_contact_scope on public.conversations;
create trigger trg_contact_scope before insert on public.conversations
    for each row execute function public.enforce_contact_scope();
drop trigger if exists trg_contact_scope on public.calls;
create trigger trg_contact_scope before insert on public.calls
    for each row execute function public.enforce_contact_scope();

-- 4. Nobody can request the admin or committee role for themselves.
drop policy if exists building_members_insert_self on public.building_members;
create policy building_members_insert_self on public.building_members for insert
    with check (profile_id = auth.uid() and status = 'pending'
                and role in ('landlord', 'tenant', 'staff', 'guard', 'vendor'));
