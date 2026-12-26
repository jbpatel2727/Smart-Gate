-- MEDIUM, reported directly by the user. create_preapproved_visit() read the
-- gate pass with a plain SELECT, then did a separate UPDATE to bump
-- uses_count -- two concurrent calls against the same one-time pass (e.g. a
-- double-tap, or two gate devices scanning the same QR within the same
-- instant) could both pass the "uses_count < max_uses" check before either
-- UPDATE committed, both insert an approved visit, and only then race on the
-- UPDATE. The pass still ends up exhausted, but two visits get let in on a
-- single-use code. Also didn't check the building's blocked list at all, and
-- didn't enforce a daily_help pass's allowed_from/allowed_to window even
-- though guard-entry.html's own UI already warns about it client-side.
--
-- Fix: SELECT ... FOR UPDATE on the gate pass so a second concurrent caller
-- blocks until the first transaction commits its uses_count bump, then
-- re-evaluates the now-updated row and correctly finds it exhausted. Also
-- added a blocked_people check (using the same e164 phone format already
-- used consistently across visitors/daily_help/blocked_people/visits) and a
-- daily_help allowed-hours check, evaluated in the building's own timezone.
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
        select 1 from public.blocked_people where building_id = p_building_id and phone = p_visitor_phone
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
            -- allowed_from <= allowed_to is a same-day window (e.g. 08:00-18:00);
            -- allowed_from > allowed_to wraps past midnight (e.g. 22:00-06:00 for
            -- a night-shift helper), which plain BETWEEN can never match.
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

revoke execute on function public.create_preapproved_visit(
    uuid, uuid, uuid, uuid, text, text, text, text, int, text, text, text, text, text, text, uuid, uuid
) from public, anon;
grant execute on function public.create_preapproved_visit(
    uuid, uuid, uuid, uuid, text, text, text, text, int, text, text, text, text, text, text, uuid, uuid
) to authenticated;
