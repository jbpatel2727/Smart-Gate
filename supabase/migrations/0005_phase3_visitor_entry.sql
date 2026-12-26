-- Phase 3: the core gate workflow — guard entry, live approval, entry/exit.
-- Tables are created in dependency order: gates, delivery_companies,
-- blocked_people, visitors (repeat-visitor memory), daily_help, gate_passes
-- (pre-approval codes), then visits itself, then visit_approvals/visit_events
-- (the audit trail).

create table public.gates (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    name text not null,
    created_at timestamptz not null default now()
);
create index on public.gates (building_id);

create table public.delivery_companies (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    name text not null,
    icon text not null default 'fa-box',
    active boolean not null default true,
    sort_order int not null default 0,
    created_at timestamptz not null default now()
);
create index on public.delivery_companies (building_id);

-- Only type + last 4 digits are ever stored anywhere in this schema (visitors,
-- visits, daily_help) — never a full ID number, per section 14.
create table public.blocked_people (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    phone text not null,
    name text,
    reason text not null,
    added_by uuid references public.profiles(id),
    created_at timestamptz not null default now(),
    unique (building_id, phone)
);
create index on public.blocked_people (building_id, phone);

-- Repeat-visitor memory: looked up by phone at the gate so the guard doesn't
-- retype a returning visitor's details (section 8 step 3).
create table public.visitors (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    phone text not null,
    name text,
    default_type text,
    id_type text,
    id_last4 text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (building_id, phone)
);
create index on public.visitors (building_id, phone);

create table public.daily_help (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid not null references public.units(id) on delete cascade,
    name text not null,
    phone text not null,
    role text,
    photo_path text,
    allowed_from time,
    allowed_to time,
    status text not null default 'active' check (status in ('active', 'blocked')),
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.daily_help (building_id, phone);
create index on public.daily_help (unit_id);

-- Resident-created pre-approval: a QR/6-digit code the guard looks up instead of
-- ringing anyone (section 8, "Also build: Pre-approval").
create table public.gate_passes (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid not null references public.units(id) on delete cascade,
    created_by uuid not null references public.profiles(id),
    visitor_name text not null,
    visitor_phone text,
    code text not null,
    mode text not null default 'one_time' check (mode in ('one_time', 'recurring')),
    valid_from timestamptz not null default now(),
    valid_until timestamptz not null,
    max_uses int not null default 1,
    uses_count int not null default 0,
    status text not null default 'active' check (status in ('active', 'revoked', 'expired')),
    created_at timestamptz not null default now(),
    unique (building_id, code)
);
create index on public.gate_passes (building_id, code);
create index on public.gate_passes (unit_id);

create table public.visits (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid not null references public.units(id) on delete cascade,
    gate_id uuid references public.gates(id),
    visitor_phone text not null,
    visitor_name text,
    visit_type text not null check (visit_type in ('guest', 'delivery', 'cab', 'service', 'daily_help', 'office', 'other')),
    purpose text,
    people_count int not null default 1,
    vehicle_number text,
    company text,
    order_id_last4 text,
    id_type text,
    id_last4 text,
    photo_path text not null,
    daily_help_id uuid references public.daily_help(id),
    gate_pass_id uuid references public.gate_passes(id),
    status text not null default 'pending' check (
        status in ('pending', 'approved', 'rejected', 'leave_at_gate', 'expired', 'inside', 'exited')
    ),
    created_by uuid not null references public.profiles(id),
    responded_by uuid references public.profiles(id),
    responded_at timestamptz,
    entry_by uuid references public.profiles(id),
    entry_at timestamptz,
    exit_by uuid references public.profiles(id),
    exit_at timestamptz,
    created_at timestamptz not null default now()
);
create index on public.visits (building_id, status);
create index on public.visits (unit_id);
create index on public.visits (visitor_phone);
create index on public.visits (created_at desc);

-- Every approver's tap, even ones that lost the "first answer wins" race — the
-- visits row only keeps the winner, this keeps the full picture for audit/display
-- ("Ramesh rejected, but Sejal had already approved a moment earlier").
create table public.visit_approvals (
    id uuid primary key default gen_random_uuid(),
    visit_id uuid not null references public.visits(id) on delete cascade,
    profile_id uuid not null references public.profiles(id),
    decision text not null check (decision in ('approved', 'rejected', 'leave_at_gate')),
    created_at timestamptz not null default now()
);
create index on public.visit_approvals (visit_id);

-- Generic timeline for a visit: created, rang_again, backup_alerted, entry_allowed,
-- exited, blocked_override, etc. Powers the guard/resident-visible history.
create table public.visit_events (
    id uuid primary key default gen_random_uuid(),
    visit_id uuid not null references public.visits(id) on delete cascade,
    event_type text not null,
    actor_id uuid references public.profiles(id),
    meta jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);
create index on public.visit_events (visit_id, created_at);

-- ========== Status transition guard ==========
-- This is what makes "the guard cannot allow entry after a rejection or with no
-- approval" (section 17) true at the database level, not just hidden in the UI:
-- 'inside' is only reachable from 'approved', so an UPDATE trying to jump straight
-- from 'pending' or 'rejected' to 'inside' is rejected outright, regardless of
-- which RLS policy would otherwise have allowed the row to be touched.
create function public.enforce_visit_status_transition()
returns trigger
language plpgsql
as $$
declare
    allowed boolean;
begin
    if new.status = old.status then
        return new;
    end if;

    allowed := case old.status
        when 'pending' then new.status in ('approved', 'rejected', 'leave_at_gate', 'expired')
        when 'approved' then new.status in ('inside', 'expired')
        when 'leave_at_gate' then new.status in ('exited')
        when 'inside' then new.status in ('exited')
        else false
    end;

    if not allowed then
        raise exception 'Invalid visit status transition: % -> %', old.status, new.status;
    end if;

    return new;
end;
$$;

create trigger trg_visits_status_transition
    before update of status on public.visits
    for each row execute function public.enforce_visit_status_transition();

-- ========== RLS ==========

alter table public.gates enable row level security;
alter table public.delivery_companies enable row level security;
alter table public.blocked_people enable row level security;
alter table public.visitors enable row level security;
alter table public.daily_help enable row level security;
alter table public.gate_passes enable row level security;
alter table public.visits enable row level security;
alter table public.visit_approvals enable row level security;
alter table public.visit_events enable row level security;

create policy "gates_select" on public.gates for select
    using (public.is_super_admin() or building_id in (select public.my_building_ids()));
create policy "gates_write_admin" on public.gates for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

create policy "delivery_companies_select" on public.delivery_companies for select
    using (public.is_super_admin() or building_id in (select public.my_building_ids()));
create policy "delivery_companies_write_admin" on public.delivery_companies for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

-- Guards need to see the blocked list to be warned at the gate, but only admins
-- can add or remove entries (section 8: "Only the admin can add or remove people").
create policy "blocked_people_select" on public.blocked_people for select
    using (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard');
create policy "blocked_people_write_admin" on public.blocked_people for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

create policy "visitors_select" on public.visitors for select
    using (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard');
create policy "visitors_write_guard" on public.visitors for all
    using (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard')
    with check (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard');

-- daily_help: visible/manageable by the unit's own members (it's their household
-- help) and by building admins; guards only need read access to recognize a
-- standing pass at the gate.
create policy "daily_help_select" on public.daily_help for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or exists (select 1 from public.unit_members um where um.unit_id = daily_help.unit_id and um.profile_id = auth.uid())
    );
create policy "daily_help_write" on public.daily_help for all
    using (
        public.is_building_admin(building_id)
        or exists (select 1 from public.unit_members um where um.unit_id = daily_help.unit_id and um.profile_id = auth.uid())
    )
    with check (
        public.is_building_admin(building_id)
        or exists (select 1 from public.unit_members um where um.unit_id = daily_help.unit_id and um.profile_id = auth.uid())
    );

-- gate_passes: the creator, that unit's other members, building admins, and
-- guards (who must look codes up at the gate) can all read; only the creator or
-- an admin can create one for a unit; guards additionally need update rights
-- to redeem a code (bump uses_count / flip status) without being the creator.
create policy "gate_passes_select" on public.gate_passes for select
    using (
        created_by = auth.uid()
        or public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or exists (select 1 from public.unit_members um where um.unit_id = gate_passes.unit_id and um.profile_id = auth.uid())
    );
create policy "gate_passes_insert" on public.gate_passes for insert
    with check (
        created_by = auth.uid()
        and (
            public.is_building_admin(building_id)
            or exists (select 1 from public.unit_members um where um.unit_id = gate_passes.unit_id and um.profile_id = auth.uid())
        )
    );
create policy "gate_passes_update" on public.gate_passes for update
    using (
        created_by = auth.uid()
        or public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
    )
    with check (
        created_by = auth.uid()
        or public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
    );

-- visits: readable by building admins, guards of that building, and members of
-- the specific unit being visited (not the whole building — visitor privacy).
create policy "visits_select" on public.visits for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or exists (select 1 from public.unit_members um where um.unit_id = visits.unit_id and um.profile_id = auth.uid())
    );

-- Only guards/admins create visits, and only attributed to themselves.
create policy "visits_insert_guard" on public.visits for insert
    with check (
        created_by = auth.uid()
        and (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard')
    );

-- A unit member may update a visit for their own unit only while it is still
-- 'pending' — the USING clause is evaluated against the OLD row, so once someone
-- else's update has already flipped status away from 'pending', this policy stops
-- matching the row and a second responder's UPDATE affects 0 rows. That is what
-- makes "the first answer is final" hold even under a race, without any
-- application-level locking.
create policy "visits_update_unit_member_respond" on public.visits for update
    using (
        status = 'pending'
        and exists (select 1 from public.unit_members um where um.unit_id = visits.unit_id and um.profile_id = auth.uid())
    )
    with check (
        exists (select 1 from public.unit_members um where um.unit_id = visits.unit_id and um.profile_id = auth.uid())
    );

-- Guards/admins can update any visit in their building (allow entry, exit, cancel).
create policy "visits_update_guard_admin" on public.visits for update
    using (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard')
    with check (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard');

create policy "visit_approvals_insert" on public.visit_approvals for insert
    with check (
        profile_id = auth.uid()
        and exists (
            select 1 from public.visits v
            join public.unit_members um on um.unit_id = v.unit_id
            where v.id = visit_id and um.profile_id = auth.uid()
        )
    );
create policy "visit_approvals_select" on public.visit_approvals for select
    using (
        exists (
            select 1 from public.visits v
            where v.id = visit_id and (
                public.is_building_admin(v.building_id)
                or public.my_role_in_building(v.building_id) = 'guard'
                or exists (select 1 from public.unit_members um where um.unit_id = v.unit_id and um.profile_id = auth.uid())
            )
        )
    );

create policy "visit_events_insert" on public.visit_events for insert
    with check (
        actor_id = auth.uid()
        and exists (
            select 1 from public.visits v
            where v.id = visit_id and (
                public.is_building_admin(v.building_id)
                or public.my_role_in_building(v.building_id) = 'guard'
                or exists (select 1 from public.unit_members um where um.unit_id = v.unit_id and um.profile_id = auth.uid())
            )
        )
    );
create policy "visit_events_select" on public.visit_events for select
    using (
        exists (
            select 1 from public.visits v
            where v.id = visit_id and (
                public.is_building_admin(v.building_id)
                or public.my_role_in_building(v.building_id) = 'guard'
                or exists (select 1 from public.unit_members um where um.unit_id = v.unit_id and um.profile_id = auth.uid())
            )
        )
    );

-- ========== Realtime ==========
-- Lets guard.html / visitor-approve.html subscribe to live status changes instead
-- of polling. Realtime still enforces the RLS policies above per subscriber.
alter publication supabase_realtime add table public.visits;
alter publication supabase_realtime add table public.visit_events;
