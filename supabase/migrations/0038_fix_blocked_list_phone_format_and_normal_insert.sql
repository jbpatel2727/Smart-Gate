-- MEDIUM, reported directly by the user. The blocked-list check added in
-- 0035 (and the original client-side check in guard-entry.html) compared
-- blocked_people.phone to the incoming visitor phone with plain string
-- equality -- '+919999900004', '919999900004', and '9999900004' are the same
-- real phone number but three different strings, so a blocked visitor could
-- walk straight past the check just by having their number stored or typed
-- in a different format than whatever's on the blocked list. The check was
-- also only ever added to create_preapproved_visit() (the standing-approval
-- fast path) -- a normal guard-created pending visit (visits_insert_guard)
-- never checked the blocked list in the database at all; guard-entry.html's
-- own client-side check is the only thing stopping it today, which a
-- compromised or buggy client can simply skip.
--
-- Fix: a canonical phone-normalization helper (strip everything but digits,
-- keep the last 10 -- the actual subscriber number regardless of country
-- code or a leading zero), used everywhere a phone is compared against the
-- blocked list, plus the same check added to visits_insert_guard so a raw
-- pending-visit insert is covered too, not just the standing-approval path.
create or replace function public.normalize_phone(p_phone text)
returns text
language sql
immutable
as $$
    select right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
$$;

create index if not exists blocked_people_phone_normalized_idx
    on public.blocked_people (building_id, public.normalize_phone(phone));

create or replace function public.create_preapproved_visit(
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
    v_building_tz text;
    v_local_time time;
begin
    if not (public.is_building_admin(p_building_id) or public.my_role_in_building(p_building_id) = 'guard') then
        raise exception 'Not a guard or admin of this building';
    end if;

    if p_visitor_phone is not null and exists (
        select 1 from public.blocked_people
        where building_id = p_building_id
          and public.normalize_phone(phone) = public.normalize_phone(p_visitor_phone)
    ) then
        raise exception 'This visitor is on the blocked list for this building';
    end if;

    if p_gate_pass_id is not null then
        select * into v_gate_pass from public.gate_passes
        where id = p_gate_pass_id and building_id = p_building_id and unit_id = p_unit_id
          and status = 'active' and valid_from <= now() and valid_until >= now() and uses_count < max_uses
        for update;
        if not found then
            raise exception 'Gate pass is invalid, expired, revoked, or already used';
        end if;
        update public.gate_passes
        set uses_count = uses_count + 1,
            status = case when mode = 'one_time' or uses_count + 1 >= max_uses then 'expired' else 'active' end
        where id = p_gate_pass_id;

    elsif p_daily_help_id is not null then
        select * into v_daily_help from public.daily_help
        where id = p_daily_help_id and building_id = p_building_id and unit_id = p_unit_id and status = 'active'
        for update;
        if not found then
            raise exception 'Daily help pass is invalid or blocked';
        end if;

        if v_daily_help.allowed_from is not null and v_daily_help.allowed_to is not null then
            select timezone into v_building_tz from public.buildings where id = p_building_id;
            v_local_time := (now() at time zone coalesce(v_building_tz, 'UTC'))::time;
            if not (
                case when v_daily_help.allowed_from <= v_daily_help.allowed_to
                    then v_local_time between v_daily_help.allowed_from and v_daily_help.allowed_to
                    else v_local_time >= v_daily_help.allowed_from or v_local_time <= v_daily_help.allowed_to
                end
            ) then
                raise exception 'Outside this daily help pass''s allowed hours (%-%)', v_daily_help.allowed_from, v_daily_help.allowed_to;
            end if;
        end if;

    elsif p_company is not null then
        select * into v_delivery from public.delivery_preapprovals
        where building_id = p_building_id and unit_id = p_unit_id and company = p_company and expires_at > now()
        order by expires_at desc limit 1
        for update;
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

drop policy "visits_insert_guard" on public.visits;
create policy "visits_insert_guard" on public.visits for insert
    with check (
        created_by = auth.uid()
        and (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard')
        and status = 'pending'
        and not exists (
            select 1 from public.blocked_people bp
            where bp.building_id = visits.building_id
              and public.normalize_phone(bp.phone) = public.normalize_phone(visits.visitor_phone)
        )
    );
