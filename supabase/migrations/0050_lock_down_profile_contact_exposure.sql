-- 0044-0047 fixed four "peer can't see peer" visibility bugs, but did it by
-- granting full-row SELECT on profiles / unit_members / building_members /
-- guard_shifts to any approved peer -- which overshot badly. Confirmed in
-- smartgate-qa-test: any resident could read every other member's email,
-- phone, and is_super_admin flag straight off public.profiles, a vendor
-- could browse the whole unit_members roster, and any resident could read
-- a guard's handover_note and full shift history off public.guard_shifts.
--
-- Fix: peers get ZERO direct row access to other people's `profiles` beyond
-- their own from now on (profiles_select_own) or admin (profiles_select_
-- building_admin, unchanged). Everything peers legitimately need -- the
-- directory, a single contact's name/phone, office-holder contacts, on-duty
-- guard status -- is now served through SECURITY DEFINER functions that
-- return only the allowed columns, with phone visibility computed per-row:
--   * admin/committee/guard contacts: phone always visible (they're the
--     building's operational contacts, not private numbers).
--   * any other resident: phone visible only if they opted in via the new
--     profiles.share_phone column (default off), OR the viewer is
--     admin/committee/guard/super_admin (people who need it to do their job).
-- Vendors never get the general directory or unit_members roster -- only
-- get_service_request_contact() for a job actually assigned to them.
-- guard_shifts loses its blanket peer-select policy entirely; residents get
-- only get_on_duty_guards(), which never surfaces handover_note or past shifts.

alter table public.profiles add column if not exists share_phone boolean not null default false;

drop policy if exists "profiles_select_building_peers" on public.profiles;

-- ---------- phone-visibility rule, shared by every function below ----------
create or replace function public.profile_phone_visible(p_viewee_id uuid, p_building_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_viewee_role text; v_share boolean; v_viewer_role text;
begin
    select role into v_viewee_role from public.building_members
        where profile_id = p_viewee_id and building_id = p_building_id and status = 'approved'
        order by case role when 'admin' then 1 when 'committee' then 2 when 'guard' then 3 else 4 end
        limit 1;

    if v_viewee_role in ('admin', 'committee', 'guard') then
        return true;
    end if;

    select share_phone into v_share from public.profiles where id = p_viewee_id;
    if coalesce(v_share, false) then
        return true;
    end if;

    v_viewer_role := public.my_role_in_building(p_building_id);
    return public.is_super_admin() or v_viewer_role in ('admin', 'committee', 'guard');
end;
$$;
revoke all on function public.profile_phone_visible(uuid, uuid) from public;
grant execute on function public.profile_phone_visible(uuid, uuid) to authenticated;

-- ---------- batched name-only lookup (forum authors, event bookers, unit occupants, ticket timelines) ----------
create or replace function public.get_profile_names(p_profile_ids uuid[])
returns table(id uuid, full_name text)
language sql
stable
security definer
set search_path = public
as $$
    select p.id, p.full_name
    from public.profiles p
    where p.id = any(p_profile_ids)
      and (p.id = auth.uid() or public.is_building_peer(p.id));
$$;
revoke all on function public.get_profile_names(uuid[]) from public;
grant execute on function public.get_profile_names(uuid[]) to authenticated;

-- ---------- single contact lookup (chat header, call screen, guard-entry escalation) ----------
create or replace function public.get_profile_contact(p_profile_id uuid, p_building_id uuid)
returns table(id uuid, full_name text, phone text)
language sql
stable
security definer
set search_path = public
as $$
    select p.id, p.full_name,
        case
            when p.id = auth.uid() then p.phone
            when public.is_building_peer(p.id) and public.profile_phone_visible(p.id, p_building_id) then p.phone
            else null
        end
    from public.profiles p
    where p.id = p_profile_id
      and (p.id = auth.uid() or public.is_building_peer(p.id));
$$;
revoke all on function public.get_profile_contact(uuid, uuid) from public;
grant execute on function public.get_profile_contact(uuid, uuid) to authenticated;

-- ---------- office-holder contacts (guard/admin/committee) -- always visible to residents ----------
create or replace function public.get_office_contacts(p_building_id uuid)
returns table(profile_id uuid, full_name text, role text, phone text)
language sql
stable
security definer
set search_path = public
as $$
    select p.id, p.full_name, bm.role, p.phone
    from public.building_members bm
    join public.profiles p on p.id = bm.profile_id
    where bm.building_id = p_building_id
      and bm.status = 'approved'
      and bm.role in ('admin', 'committee', 'guard')
      and bm.profile_id <> auth.uid()
      and exists (
          select 1 from public.building_members me
          where me.profile_id = auth.uid() and me.building_id = p_building_id and me.status = 'approved'
      );
$$;
revoke all on function public.get_office_contacts(uuid) from public;
grant execute on function public.get_office_contacts(uuid) to authenticated;

-- ---------- on-duty guard(s) -- name + id only, never handover_note or shift history ----------
create or replace function public.get_on_duty_guards(p_building_id uuid)
returns table(guard_id uuid, full_name text)
language sql
stable
security definer
set search_path = public
as $$
    select gs.guard_id, p.full_name
    from public.guard_shifts gs
    join public.profiles p on p.id = gs.guard_id
    where gs.building_id = p_building_id
      and gs.shift_end is null
      and exists (
          select 1 from public.building_members me
          where me.profile_id = auth.uid() and me.building_id = p_building_id and me.status = 'approved'
      )
    order by gs.shift_start asc;
$$;
revoke all on function public.get_on_duty_guards(uuid) from public;
grant execute on function public.get_on_duty_guards(uuid) to authenticated;

-- ---------- building directory (member.html) -- excludes vendors entirely, both as viewer and as listing ----------
create or replace function public.get_building_directory(p_building_id uuid)
returns table(
    profile_id uuid, full_name text, phone text, role text, relation text,
    block_id uuid, block_name text, unit_label text, unit_number text
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_caller_role text;
begin
    v_caller_role := public.my_role_in_building(p_building_id);
    if v_caller_role is null or v_caller_role = 'vendor' then
        return;
    end if;

    return query
    select p.id, p.full_name, bm.role,
        case when public.profile_phone_visible(p.id, p_building_id) then p.phone else null end,
        um.relation, bl.id, bl.name, u.label, u.number
    from public.unit_members um
    join public.units u on u.id = um.unit_id and u.building_id = p_building_id
    left join public.blocks bl on bl.id = u.block_id
    join public.profiles p on p.id = um.profile_id
    join public.building_members bm on bm.profile_id = p.id and bm.building_id = p_building_id and bm.status = 'approved'
    where bm.role <> 'vendor';
end;
$$;
revoke all on function public.get_building_directory(uuid) from public;
grant execute on function public.get_building_directory(uuid) to authenticated;

-- ---------- job-scoped contact for the assigned vendor (never the general directory) ----------
create or replace function public.get_service_request_contact(p_service_request_id uuid)
returns table(id uuid, full_name text, phone text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_sr record; v_allowed boolean; v_is_vendor boolean; v_is_creator boolean;
begin
    select * into v_sr from public.service_requests where id = p_service_request_id;
    if not found then return; end if;

    v_is_creator := (v_sr.created_by = auth.uid());
    v_is_vendor := exists (select 1 from public.vendors v where v.id = v_sr.vendor_id and v.profile_id = auth.uid());

    v_allowed := public.is_building_admin(v_sr.building_id)
        or v_is_creator
        or v_is_vendor
        or (v_sr.unit_id is not null and exists (select 1 from public.unit_members um where um.unit_id = v_sr.unit_id and um.profile_id = auth.uid()))
        or (v_sr.unit_id is null and v_sr.building_id in (select public.my_building_ids()));
    if not v_allowed then return; end if;

    return query
    select p.id, p.full_name,
        case when public.is_building_admin(v_sr.building_id) or v_is_creator or v_is_vendor
             then p.phone else null end
    from public.profiles p where p.id = v_sr.created_by;
end;
$$;
revoke all on function public.get_service_request_contact(uuid) from public;
grant execute on function public.get_service_request_contact(uuid) to authenticated;

-- ---------- unit_members: vendors no longer get the building-wide roster ----------
drop policy if exists unit_members_select on public.unit_members;
create policy unit_members_select on public.unit_members for select
using (
    unit_id in (select my_unit_ids())
    or exists (
        select 1 from public.units u
        where u.id = unit_members.unit_id and u.building_id in (select my_building_ids())
          and coalesce(public.my_role_in_building(u.building_id), '') <> 'vendor'
    )
    or exists (
        select 1 from public.units u
        where u.id = unit_members.unit_id and is_building_admin(u.building_id)
    )
);

-- ---------- guard_shifts: drop the blanket peer policy; residents use get_on_duty_guards() instead ----------
drop policy if exists guard_shifts_select_peer on public.guard_shifts;
