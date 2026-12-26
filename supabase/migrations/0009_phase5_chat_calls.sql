-- Phase 5: chat, voice/video calls (LiveKit), guard shifts, SOS.

create table public.guard_shifts (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    guard_id uuid not null references public.profiles(id),
    shift_start timestamptz not null default now(),
    shift_end timestamptz,
    handover_note text,
    created_at timestamptz not null default now()
);
create index on public.guard_shifts (building_id, shift_end);
create index on public.guard_shifts (guard_id);

-- One row per *pair* of people, enforced as a true unordered pair by requiring
-- member_a < member_b and always inserting/querying with ids sorted that way
-- client-side — avoids needing a second mirrored row for (b,a).
create table public.conversations (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    member_a uuid not null references public.profiles(id),
    member_b uuid not null references public.profiles(id),
    created_at timestamptz not null default now(),
    check (member_a < member_b),
    unique (building_id, member_a, member_b)
);
create index on public.conversations (member_a);
create index on public.conversations (member_b);

create table public.messages (
    id uuid primary key default gen_random_uuid(),
    conversation_id uuid not null references public.conversations(id) on delete cascade,
    sender_id uuid not null references public.profiles(id),
    body text,
    photo_path text,
    sent_at timestamptz not null default now(),
    delivered_at timestamptz,
    read_at timestamptz,
    check (body is not null or photo_path is not null)
);
create index on public.messages (conversation_id, sent_at);

create table public.calls (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    caller_id uuid not null references public.profiles(id),
    callee_id uuid references public.profiles(id),
    call_type text not null default 'voice' check (call_type in ('voice', 'video')),
    room_name text not null,
    status text not null default 'ringing' check (status in ('ringing', 'answered', 'missed', 'declined', 'ended')),
    started_at timestamptz not null default now(),
    answered_at timestamptz,
    ended_at timestamptz,
    duration_seconds int,
    created_at timestamptz not null default now()
);
create index on public.calls (building_id);
create index on public.calls (callee_id, status);
create index on public.calls (caller_id);

-- "SOS button: alerts all guards and the committee with the unit number"
-- (section 10). Not in the minimum table list in section 13, but the feature is
-- explicitly required and this is the natural way to give it an audit trail and
-- a resolve/close workflow for guards and admins.
create table public.sos_alerts (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid not null references public.units(id) on delete cascade,
    raised_by uuid not null references public.profiles(id),
    status text not null default 'active' check (status in ('active', 'resolved')),
    resolved_by uuid references public.profiles(id),
    resolved_at timestamptz,
    created_at timestamptz not null default now()
);
create index on public.sos_alerts (building_id, status);

-- ========== RLS ==========

alter table public.guard_shifts enable row level security;
alter table public.conversations enable row level security;
alter table public.messages enable row level security;
alter table public.calls enable row level security;
alter table public.sos_alerts enable row level security;

create policy "guard_shifts_select" on public.guard_shifts for select
    using (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard');
create policy "guard_shifts_insert_self" on public.guard_shifts for insert
    with check (guard_id = auth.uid() and public.my_role_in_building(building_id) = 'guard');
create policy "guard_shifts_update_self_or_admin" on public.guard_shifts for update
    using (guard_id = auth.uid() or public.is_building_admin(building_id))
    with check (guard_id = auth.uid() or public.is_building_admin(building_id));

create policy "conversations_select" on public.conversations for select
    using (auth.uid() = member_a or auth.uid() = member_b);
create policy "conversations_insert" on public.conversations for insert
    with check (auth.uid() = member_a or auth.uid() = member_b);

create policy "messages_select" on public.messages for select
    using (exists (
        select 1 from public.conversations c
        where c.id = conversation_id and (c.member_a = auth.uid() or c.member_b = auth.uid())
    ));
create policy "messages_insert" on public.messages for insert
    with check (
        sender_id = auth.uid()
        and exists (
            select 1 from public.conversations c
            where c.id = conversation_id and (c.member_a = auth.uid() or c.member_b = auth.uid())
        )
    );
-- Lets the recipient (or sender) flip delivered_at/read_at as messages are
-- received and viewed — not security-sensitive, just status ticks on a
-- conversation you're already a participant of.
create policy "messages_update_status" on public.messages for update
    using (exists (
        select 1 from public.conversations c
        where c.id = conversation_id and (c.member_a = auth.uid() or c.member_b = auth.uid())
    ))
    with check (exists (
        select 1 from public.conversations c
        where c.id = conversation_id and (c.member_a = auth.uid() or c.member_b = auth.uid())
    ));

create policy "calls_select" on public.calls for select
    using (caller_id = auth.uid() or callee_id = auth.uid() or public.is_building_admin(building_id));
create policy "calls_insert" on public.calls for insert
    with check (caller_id = auth.uid());
create policy "calls_update" on public.calls for update
    using (caller_id = auth.uid() or callee_id = auth.uid())
    with check (caller_id = auth.uid() or callee_id = auth.uid());

create policy "sos_alerts_select" on public.sos_alerts for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or exists (select 1 from public.unit_members um where um.unit_id = sos_alerts.unit_id and um.profile_id = auth.uid())
    );
create policy "sos_alerts_insert" on public.sos_alerts for insert
    with check (
        raised_by = auth.uid()
        and exists (select 1 from public.unit_members um where um.unit_id = sos_alerts.unit_id and um.profile_id = auth.uid())
    );
create policy "sos_alerts_update_resolve" on public.sos_alerts for update
    using (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard')
    with check (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard');

-- ========== Realtime ==========
alter publication supabase_realtime add table public.messages;
alter publication supabase_realtime add table public.calls;
alter publication supabase_realtime add table public.sos_alerts;
