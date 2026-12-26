-- Phase 4: push notification registration + delivery pre-approval windows.

-- One row per device/browser a profile has granted notification permission on.
-- The send-push Edge Function reads this table with the service-role key
-- (bypassing RLS entirely, by design — only server-side code should ever read
-- another person's tokens), so the RLS below only needs to cover the owning
-- user managing their own rows from the client.
create table public.device_tokens (
    id uuid primary key default gen_random_uuid(),
    profile_id uuid not null references public.profiles(id) on delete cascade,
    token text not null,
    platform text not null default 'web' check (platform in ('web', 'android', 'ios')),
    created_at timestamptz not null default now(),
    unique (profile_id, token)
);
create index on public.device_tokens (profile_id);

alter table public.device_tokens enable row level security;

create policy "device_tokens_select_self" on public.device_tokens for select
    using (profile_id = auth.uid());
create policy "device_tokens_insert_self" on public.device_tokens for insert
    with check (profile_id = auth.uid());
create policy "device_tokens_delete_self" on public.device_tokens for delete
    using (profile_id = auth.uid());

-- "I'm expecting a delivery from <company> in the next 1-4 hours" (section 9).
-- guard-entry.html checks this when a delivery-type visit is created for that
-- unit/company and, if active, auto-approves with a notification instead of a
-- full ring — the resident already told the app to expect this.
create table public.delivery_preapprovals (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid not null references public.units(id) on delete cascade,
    created_by uuid not null references public.profiles(id),
    company text not null,
    expires_at timestamptz not null,
    created_at timestamptz not null default now()
);
create index on public.delivery_preapprovals (unit_id, company, expires_at);
create index on public.delivery_preapprovals (building_id);

alter table public.delivery_preapprovals enable row level security;

create policy "delivery_preapprovals_select" on public.delivery_preapprovals for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or exists (select 1 from public.unit_members um where um.unit_id = delivery_preapprovals.unit_id and um.profile_id = auth.uid())
    );
create policy "delivery_preapprovals_insert" on public.delivery_preapprovals for insert
    with check (
        created_by = auth.uid()
        and exists (select 1 from public.unit_members um where um.unit_id = delivery_preapprovals.unit_id and um.profile_id = auth.uid())
    );
create policy "delivery_preapprovals_delete" on public.delivery_preapprovals for delete
    using (created_by = auth.uid() or public.is_building_admin(building_id));
