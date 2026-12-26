-- Phase 1: multi-tenant skeleton — buildings/blocks/units, profiles, membership,
-- role approval gate, and an append-only audit log. Every later phase's tables
-- (visitors, bills, service_requests, ...) hang off building_id / unit_id / profile_id
-- defined here.

create extension if not exists pgcrypto;

-- ========== Core tables ==========

create table public.buildings (
    id uuid primary key default gen_random_uuid(),
    name text not null,
    type text not null check (type in ('residential', 'commercial', 'mixed')),
    address text,
    timezone text not null default 'Asia/Kolkata',
    settings jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

create table public.blocks (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    name text not null,
    kind text not null default 'wing' check (kind in ('wing', 'tower', 'block')),
    sort_order int not null default 0,
    created_at timestamptz not null default now()
);
create index on public.blocks (building_id);

create table public.units (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    block_id uuid references public.blocks(id) on delete set null,
    floor text,
    number text not null,
    kind text not null default 'flat' check (kind in ('flat', 'office', 'shop')),
    label text,
    created_at timestamptz not null default now()
);
create index on public.units (building_id);
create index on public.units (block_id);

-- Extends auth.users. A row is created automatically by handle_new_user() below.
create table public.profiles (
    id uuid primary key references auth.users(id) on delete cascade,
    full_name text,
    phone text unique,
    preferred_language text not null default 'en' check (preferred_language in ('en', 'gu', 'hi')),
    is_super_admin boolean not null default false,
    created_at timestamptz not null default now()
);
create index on public.profiles (phone);

-- A profile's role within one building. status='pending' until an admin approves —
-- this is the admin-approval gate required in section 7 of the spec.
create table public.building_members (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    profile_id uuid not null references public.profiles(id) on delete cascade,
    role text not null check (role in ('admin', 'committee', 'guard', 'vendor', 'landlord', 'tenant', 'staff')),
    status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
    approved_by uuid references public.profiles(id),
    approved_at timestamptz,
    created_at timestamptz not null default now(),
    unique (building_id, profile_id, role)
);
create index on public.building_members (building_id, status);
create index on public.building_members (profile_id);

-- Links a profile to a specific unit (one person can have more than one unit/role,
-- per section 7). relation distinguishes owner/tenant/family for that unit.
create table public.unit_members (
    id uuid primary key default gen_random_uuid(),
    unit_id uuid not null references public.units(id) on delete cascade,
    profile_id uuid not null references public.profiles(id) on delete cascade,
    relation text not null check (relation in ('owner', 'tenant', 'family')),
    is_primary boolean not null default false,
    created_at timestamptz not null default now(),
    unique (unit_id, profile_id)
);
create index on public.unit_members (unit_id);
create index on public.unit_members (profile_id);

-- Append-only. No update/delete policy is defined anywhere for this table, which
-- combined with RLS means those operations are always denied — satisfies the
-- "audit log that cannot be edited" requirement in section 14.
create table public.audit_logs (
    id uuid primary key default gen_random_uuid(),
    building_id uuid references public.buildings(id) on delete set null,
    actor_id uuid references public.profiles(id),
    action text not null,
    entity text not null,
    entity_id uuid,
    before jsonb,
    after jsonb,
    created_at timestamptz not null default now()
);
create index on public.audit_logs (building_id, created_at desc);
create index on public.audit_logs (entity, entity_id);

-- ========== auth.users -> profiles bridge ==========

create function public.handle_new_user()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
    insert into public.profiles (id, full_name, phone)
    values (new.id, new.raw_user_meta_data ->> 'full_name', new.phone);
    return new;
end;
$$;

create trigger on_auth_user_created
    after insert on auth.users
    for each row execute function public.handle_new_user();

-- ========== RLS helper functions ==========
-- security definer + fixed search_path so these can be called from RLS policies on
-- building_members itself without recursing back into RLS (the classic Postgres RLS
-- self-reference trap).

create function public.is_super_admin()
returns boolean
language sql
security definer set search_path = public
stable
as $$
    select coalesce((select is_super_admin from public.profiles where id = auth.uid()), false);
$$;

create function public.my_building_ids()
returns setof uuid
language sql
security definer set search_path = public
stable
as $$
    select building_id from public.building_members
    where profile_id = auth.uid() and status = 'approved';
$$;

create function public.my_role_in_building(target_building_id uuid)
returns text
language sql
security definer set search_path = public
stable
as $$
    select role from public.building_members
    where profile_id = auth.uid() and building_id = target_building_id and status = 'approved'
    limit 1;
$$;

create function public.is_building_admin(target_building_id uuid)
returns boolean
language sql
security definer set search_path = public
stable
as $$
    select public.is_super_admin() or public.my_role_in_building(target_building_id) in ('admin', 'committee');
$$;

-- ========== RLS ==========

alter table public.buildings enable row level security;
alter table public.blocks enable row level security;
alter table public.units enable row level security;
alter table public.profiles enable row level security;
alter table public.building_members enable row level security;
alter table public.unit_members enable row level security;
alter table public.audit_logs enable row level security;

-- buildings: members (and super admins) can read; only super admins create buildings
-- (onboarding a new building is a platform-level action); building admins/committee
-- can update their own building's settings.
create policy "buildings_select" on public.buildings for select
    using (public.is_super_admin() or id in (select public.my_building_ids()));

create policy "buildings_insert_super_admin" on public.buildings for insert
    with check (public.is_super_admin());

create policy "buildings_update_admin" on public.buildings for update
    using (public.is_building_admin(id));

-- blocks / units: readable by building members, writable by building admins.
create policy "blocks_select" on public.blocks for select
    using (public.is_super_admin() or building_id in (select public.my_building_ids()));
create policy "blocks_write" on public.blocks for all
    using (public.is_building_admin(building_id))
    with check (public.is_building_admin(building_id));

create policy "units_select" on public.units for select
    using (public.is_super_admin() or building_id in (select public.my_building_ids()));
create policy "units_write" on public.units for all
    using (public.is_building_admin(building_id))
    with check (public.is_building_admin(building_id));

-- profiles: everyone can read their own row; building admins can read profiles of
-- people who belong to one of their buildings (needed to show member directories).
create policy "profiles_select_self" on public.profiles for select
    using (id = auth.uid());
create policy "profiles_select_building_admin" on public.profiles for select
    using (
        public.is_super_admin() or exists (
            select 1 from public.building_members bm
            where bm.profile_id = public.profiles.id
              and bm.status = 'approved'
              and public.is_building_admin(bm.building_id)
        )
    );
create policy "profiles_update_self" on public.profiles for update
    using (id = auth.uid());

-- building_members: a user can see their own memberships; building admins can see
-- and approve/reject memberships in their own building. A user can self-request to
-- join a building (always starts 'pending' — the admin-approval gate).
create policy "building_members_select_self" on public.building_members for select
    using (profile_id = auth.uid());
create policy "building_members_select_admin" on public.building_members for select
    using (public.is_building_admin(building_id));
create policy "building_members_insert_self" on public.building_members for insert
    with check (profile_id = auth.uid() and status = 'pending');
create policy "building_members_update_admin" on public.building_members for update
    using (public.is_building_admin(building_id));

-- unit_members: visible to the member themselves, other members of the same unit
-- (family can see each other), and building admins; writable by building admins.
create policy "unit_members_select" on public.unit_members for select
    using (
        profile_id = auth.uid()
        or exists (
            select 1 from public.unit_members um2
            where um2.unit_id = public.unit_members.unit_id and um2.profile_id = auth.uid()
        )
        or exists (
            select 1 from public.units u where u.id = unit_id and public.is_building_admin(u.building_id)
        )
    );
create policy "unit_members_write_admin" on public.unit_members for all
    using (exists (select 1 from public.units u where u.id = unit_id and public.is_building_admin(u.building_id)))
    with check (exists (select 1 from public.units u where u.id = unit_id and public.is_building_admin(u.building_id)));

-- audit_logs: any approved building member can write an entry (the app logs actions
-- as the acting user); only building admins can read the trail. No update/delete
-- policy exists for any role, so those operations are always rejected by RLS.
create policy "audit_logs_insert" on public.audit_logs for insert
    with check (
        actor_id = auth.uid()
        and (building_id is null or building_id in (select public.my_building_ids()))
    );
create policy "audit_logs_select_admin" on public.audit_logs for select
    using (building_id is null or public.is_building_admin(building_id));
