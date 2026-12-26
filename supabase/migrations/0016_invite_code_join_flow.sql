-- New feature (QA-driven): section 4 of the master test plan assumes a
-- self-service "join with a building code" flow. It didn't exist — the only way
-- a building_members row could ever be created was direct SQL. This adds a
-- short human-readable join_code per building and a narrow RPC that looks a
-- building up by code and files a pending membership request — the same
-- admin-approval gate as everything else, the code only gets you to the door.

alter table public.buildings add column join_code text unique;

update public.buildings
set join_code = upper(substr(md5(random()::text || id::text), 1, 8))
where join_code is null;

alter table public.buildings alter column join_code set not null;
alter table public.buildings alter column join_code set default upper(substr(md5(random()::text), 1, 8));

-- SECURITY DEFINER is required here: buildings_select only lets existing members
-- read a building's row, so a brand-new user with zero memberships cannot look
-- up a building by code through a normal SELECT. This function is the one
-- narrow, controlled bypass — it only ever returns the building's own
-- name/type for an exact code match, and only ever inserts a 'pending' row
-- (never 'approved') for the CALLING user, never anyone else.
--
-- Output column is "joined_building_id", not "building_id" — the latter
-- collided with (and shadowed) the "building_id" column reference inside this
-- function's own "on conflict (building_id, ...)" clause below, caught by the
-- QA test suite (supabase/tests/security_rls.sql) actually invoking this
-- function rather than just reading it.
create function public.request_join_by_code(p_code text, p_role text)
returns table (joined_building_id uuid, building_name text, building_type text)
language plpgsql
security definer set search_path = public
as $$
declare
    v_building record;
begin
    if auth.uid() is null then
        raise exception 'Not signed in';
    end if;

    -- Self-service codes only ever grant resident/staff-tier roles. Admin/
    -- committee access always goes through an existing admin approving someone
    -- directly — a leaked join code must never be a path to building-admin.
    if p_role not in ('landlord', 'tenant', 'staff', 'guard', 'vendor') then
        raise exception 'Invalid role for self-service join';
    end if;

    select id, name, type into v_building
    from public.buildings
    where join_code = upper(trim(p_code));

    if not found then
        raise exception 'Invalid invite code';
    end if;

    insert into public.building_members (building_id, profile_id, role, status)
    values (v_building.id, auth.uid(), p_role, 'pending')
    on conflict (building_id, profile_id, role) do nothing;

    return query select v_building.id, v_building.name, v_building.type;
end;
$$;

-- Must revoke from anon explicitly, not just public — Supabase's project
-- template grants EXECUTE on every new public-schema function directly to
-- anon/authenticated/service_role at creation time, separately from the
-- ordinary PUBLIC grant, so revoking only "from public" leaves anon with
-- access. Caught by the QA pass's advisor check actually re-verifying grants
-- after applying this migration, not just reading it.
revoke execute on function public.request_join_by_code(text, text) from public, anon;
grant execute on function public.request_join_by_code(text, text) to authenticated;
