-- Phase 2: vehicles table, and two RLS fixes found while building the admin
-- approval flow and the "set my primary address" flow.

-- Fix: admins must be able to see the PROFILE (name/phone) of a user whose
-- building_members row is still 'pending' in order to decide whether to approve
-- them. The Phase 1 policy only allowed this for 'approved' members, which made
-- the approval screen unbuildable (an admin would see a request with no name).
drop policy "profiles_select_building_admin" on public.profiles;
create policy "profiles_select_building_admin" on public.profiles for select
    using (
        public.is_super_admin() or exists (
            select 1 from public.building_members bm
            where bm.profile_id = public.profiles.id
              and bm.status in ('pending', 'approved')
              and public.is_building_admin(bm.building_id)
        )
    );

-- A resident can update their own unit_members row (e.g. toggle is_primary when
-- they have more than one linked unit) without needing admin rights.
create policy "unit_members_update_self" on public.unit_members for update
    using (profile_id = auth.uid())
    with check (profile_id = auth.uid());

create table public.vehicles (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid not null references public.units(id) on delete cascade,
    profile_id uuid not null references public.profiles(id) on delete cascade,
    vehicle_type text not null default 'car' check (vehicle_type in ('car', 'bike', 'other')),
    model text,
    plate_number text not null,
    parking_slot text,
    created_at timestamptz not null default now()
);
create index on public.vehicles (building_id);
create index on public.vehicles (unit_id);

alter table public.vehicles enable row level security;

-- Visible to: the owner, anyone else linked to the same unit (family sharing a
-- flat can see each other's vehicles, mirroring unit_members_select), and
-- building admins.
create policy "vehicles_select" on public.vehicles for select
    using (
        profile_id = auth.uid()
        or exists (
            select 1 from public.unit_members um
            where um.unit_id = public.vehicles.unit_id and um.profile_id = auth.uid()
        )
        or public.is_building_admin(building_id)
    );

-- A resident can only register a vehicle under a unit they are actually linked
-- to; admins can register a vehicle under any unit in their building.
create policy "vehicles_insert" on public.vehicles for insert
    with check (
        (
            profile_id = auth.uid()
            and exists (select 1 from public.unit_members um where um.unit_id = vehicles.unit_id and um.profile_id = auth.uid())
        )
        or public.is_building_admin(building_id)
    );

-- Separate update/delete policies (not "for all") so this stays scoped to those
-- two commands only — insert already has its own stricter unit-linkage check above,
-- and an "all" policy here would silently override it since Postgres OR's policies
-- together per command.
create policy "vehicles_update" on public.vehicles for update
    using (profile_id = auth.uid() or public.is_building_admin(building_id))
    with check (profile_id = auth.uid() or public.is_building_admin(building_id));

create policy "vehicles_delete" on public.vehicles for delete
    using (profile_id = auth.uid() or public.is_building_admin(building_id));
