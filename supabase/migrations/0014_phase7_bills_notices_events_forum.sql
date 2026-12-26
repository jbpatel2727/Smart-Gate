-- Phase 7: bills, notices/polls/forms, events, forum, profile (family/pets),
-- rentals. Six mostly-independent subsystems in one migration.

-- ========== Bills & Payments ==========

create table public.bills (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid not null references public.units(id) on delete cascade,
    bill_type text not null default 'maintenance',
    period_label text not null,
    amount numeric not null,
    due_date date,
    status text not null default 'unpaid' check (status in ('unpaid', 'awaiting_confirmation', 'paid')),
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.bills (unit_id, status);
create index on public.bills (building_id);

-- "the bill stays awaiting confirmation until the treasurer confirms it"
create table public.payments (
    id uuid primary key default gen_random_uuid(),
    bill_id uuid not null references public.bills(id) on delete cascade,
    submitted_by uuid not null references public.profiles(id),
    payment_method text not null default 'upi' check (payment_method in ('upi', 'cash', 'cheque', 'bank_transfer')),
    txn_reference text,
    status text not null default 'pending' check (status in ('pending', 'confirmed', 'rejected')),
    submitted_at timestamptz not null default now(),
    confirmed_by uuid references public.profiles(id),
    confirmed_at timestamptz
);
create index on public.payments (bill_id);

-- ========== Notices / Polls / Forms (one unified table, like the original mock) ==========

create table public.notices (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    notice_type text not null check (notice_type in ('notice', 'acknowledgment', 'poll', 'form')),
    category text not null default 'General',
    title text not null,
    description text,
    location text,
    event_at timestamptz,
    poll_options jsonb,
    form_label text,
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.notices (building_id, created_at desc);

create table public.notice_responses (
    id uuid primary key default gen_random_uuid(),
    notice_id uuid not null references public.notices(id) on delete cascade,
    unit_id uuid references public.units(id),
    profile_id uuid not null references public.profiles(id),
    response_type text not null check (response_type in ('read', 'poll_vote', 'form_submit', 'acknowledged')),
    poll_option text,
    form_response text,
    created_at timestamptz not null default now()
);
create index on public.notice_responses (notice_id);
-- "polls (one vote per unit)" — enforced here, not just in the UI.
create unique index notice_responses_one_vote_per_unit
    on public.notice_responses (notice_id, unit_id) where response_type = 'poll_vote';
create unique index notice_responses_one_read_per_profile
    on public.notice_responses (notice_id, profile_id) where response_type = 'read';

-- ========== Events ==========

create table public.events (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    name text not null,
    description text,
    location text,
    event_at timestamptz not null,
    seat_limit int,
    image_url text,
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.events (building_id, event_at);

create table public.event_bookings (
    id uuid primary key default gen_random_uuid(),
    event_id uuid not null references public.events(id) on delete cascade,
    unit_id uuid references public.units(id),
    profile_id uuid not null references public.profiles(id),
    seats int not null default 1,
    created_at timestamptz not null default now()
);
create index on public.event_bookings (event_id);

create function public.enforce_event_seat_limit()
returns trigger
language plpgsql
as $$
declare
    v_limit int;
    v_booked int;
begin
    select seat_limit into v_limit from public.events where id = new.event_id;
    if v_limit is not null then
        select coalesce(sum(seats), 0) into v_booked from public.event_bookings where event_id = new.event_id;
        if v_booked + new.seats > v_limit then
            raise exception 'Not enough seats remaining for this event';
        end if;
    end if;
    return new;
end;
$$;

create trigger trg_event_seat_limit
    before insert on public.event_bookings
    for each row execute function public.enforce_event_seat_limit();

-- ========== Forum ==========

create table public.forum_posts (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    author_id uuid not null references public.profiles(id),
    category text not null default 'General',
    title text not null,
    body text not null,
    created_at timestamptz not null default now()
);
create index on public.forum_posts (building_id, created_at desc);

create table public.forum_comments (
    id uuid primary key default gen_random_uuid(),
    post_id uuid not null references public.forum_posts(id) on delete cascade,
    author_id uuid not null references public.profiles(id),
    body text not null,
    created_at timestamptz not null default now()
);
create index on public.forum_comments (post_id, created_at);

create table public.forum_likes (
    id uuid primary key default gen_random_uuid(),
    post_id uuid not null references public.forum_posts(id) on delete cascade,
    profile_id uuid not null references public.profiles(id),
    created_at timestamptz not null default now(),
    unique (post_id, profile_id)
);

-- ========== Profile: family & pets (vehicles and daily_help tables already exist) ==========

create table public.family_members (
    id uuid primary key default gen_random_uuid(),
    unit_id uuid not null references public.units(id) on delete cascade,
    name text not null,
    relation text,
    phone text,
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.family_members (unit_id);

create table public.pets (
    id uuid primary key default gen_random_uuid(),
    unit_id uuid not null references public.units(id) on delete cascade,
    name text not null,
    species text,
    breed text,
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.pets (unit_id);

-- ========== Rentals ==========

create table public.rental_agreements (
    id uuid primary key default gen_random_uuid(),
    unit_id uuid not null references public.units(id) on delete cascade,
    tenant_name text not null,
    tenant_phone text,
    landlord_profile_id uuid references public.profiles(id),
    start_date date not null,
    end_date date,
    rent_amount numeric,
    deposit_amount numeric,
    status text not null default 'active' check (status in ('active', 'ended')),
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.rental_agreements (unit_id);

-- ========== Supporting columns ==========

-- Canonical occupancy value is 'rented' everywhere (bug #8 — the original code
-- had "Rented" on one page and "Rental" on the other).
alter table public.units add column occupancy_status text not null default 'self_occupied'
    check (occupancy_status in ('self_occupied', 'rented', 'vacant'));
alter table public.profiles add column email text;

-- A unit's own members can update their own unit (occupancy status toggle from
-- profile.html) without needing admin rights — additive alongside the existing
-- admin-only units_write policy from Phase 1.
create policy "units_update_member" on public.units for update
    using (exists (select 1 from public.unit_members um where um.unit_id = units.id and um.profile_id = auth.uid()))
    with check (exists (select 1 from public.unit_members um where um.unit_id = units.id and um.profile_id = auth.uid()));

-- ========== RLS ==========

alter table public.bills enable row level security;
alter table public.payments enable row level security;
alter table public.notices enable row level security;
alter table public.notice_responses enable row level security;
alter table public.events enable row level security;
alter table public.event_bookings enable row level security;
alter table public.forum_posts enable row level security;
alter table public.forum_comments enable row level security;
alter table public.forum_likes enable row level security;
alter table public.family_members enable row level security;
alter table public.pets enable row level security;
alter table public.rental_agreements enable row level security;

create policy "bills_select" on public.bills for select
    using (public.is_building_admin(building_id) or exists (select 1 from public.unit_members um where um.unit_id = bills.unit_id and um.profile_id = auth.uid()));
create policy "bills_write_admin" on public.bills for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

create policy "payments_select" on public.payments for select
    using (
        submitted_by = auth.uid()
        or exists (select 1 from public.bills b where b.id = bill_id and (public.is_building_admin(b.building_id) or exists (select 1 from public.unit_members um where um.unit_id = b.unit_id and um.profile_id = auth.uid())))
    );
create policy "payments_insert" on public.payments for insert
    with check (
        submitted_by = auth.uid()
        and exists (select 1 from public.bills b join public.unit_members um on um.unit_id = b.unit_id where b.id = bill_id and um.profile_id = auth.uid())
    );
create policy "payments_update_admin" on public.payments for update
    using (exists (select 1 from public.bills b where b.id = bill_id and public.is_building_admin(b.building_id)))
    with check (exists (select 1 from public.bills b where b.id = bill_id and public.is_building_admin(b.building_id)));

create policy "notices_select" on public.notices for select
    using (building_id in (select public.my_building_ids()) or public.is_super_admin());
create policy "notices_write_admin" on public.notices for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

create policy "notice_responses_select" on public.notice_responses for select
    using (
        profile_id = auth.uid()
        or exists (select 1 from public.notices n where n.id = notice_id and public.is_building_admin(n.building_id))
    );
create policy "notice_responses_insert" on public.notice_responses for insert
    with check (
        profile_id = auth.uid()
        and (unit_id is null or exists (select 1 from public.unit_members um where um.unit_id = notice_responses.unit_id and um.profile_id = auth.uid()))
    );

create policy "events_select" on public.events for select
    using (building_id in (select public.my_building_ids()) or public.is_super_admin());
create policy "events_write_admin" on public.events for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

create policy "event_bookings_select" on public.event_bookings for select
    using (
        profile_id = auth.uid()
        or exists (select 1 from public.events e where e.id = event_id and public.is_building_admin(e.building_id))
    );
create policy "event_bookings_insert" on public.event_bookings for insert
    with check (profile_id = auth.uid());
create policy "event_bookings_delete_own" on public.event_bookings for delete
    using (profile_id = auth.uid() or exists (select 1 from public.events e where e.id = event_id and public.is_building_admin(e.building_id)));

create policy "forum_posts_select" on public.forum_posts for select
    using (building_id in (select public.my_building_ids()) or public.is_super_admin());
create policy "forum_posts_insert" on public.forum_posts for insert
    with check (author_id = auth.uid() and building_id in (select public.my_building_ids()));
create policy "forum_posts_delete" on public.forum_posts for delete
    using (author_id = auth.uid() or public.is_building_admin(building_id));

create policy "forum_comments_select" on public.forum_comments for select
    using (exists (select 1 from public.forum_posts p where p.id = post_id and (p.building_id in (select public.my_building_ids()))));
create policy "forum_comments_insert" on public.forum_comments for insert
    with check (author_id = auth.uid() and exists (select 1 from public.forum_posts p where p.id = post_id and p.building_id in (select public.my_building_ids())));
create policy "forum_comments_delete" on public.forum_comments for delete
    using (author_id = auth.uid() or exists (select 1 from public.forum_posts p where p.id = post_id and public.is_building_admin(p.building_id)));

create policy "forum_likes_select" on public.forum_likes for select
    using (exists (select 1 from public.forum_posts p where p.id = post_id and p.building_id in (select public.my_building_ids())));
create policy "forum_likes_insert" on public.forum_likes for insert
    with check (profile_id = auth.uid());
create policy "forum_likes_delete" on public.forum_likes for delete
    using (profile_id = auth.uid());

create policy "family_members_select" on public.family_members for select
    using (public.is_building_admin((select building_id from public.units where id = unit_id)) or exists (select 1 from public.unit_members um where um.unit_id = family_members.unit_id and um.profile_id = auth.uid()));
create policy "family_members_write" on public.family_members for all
    using (exists (select 1 from public.unit_members um where um.unit_id = family_members.unit_id and um.profile_id = auth.uid()) or public.is_building_admin((select building_id from public.units where id = unit_id)))
    with check (exists (select 1 from public.unit_members um where um.unit_id = family_members.unit_id and um.profile_id = auth.uid()) or public.is_building_admin((select building_id from public.units where id = unit_id)));

create policy "pets_select" on public.pets for select
    using (public.is_building_admin((select building_id from public.units where id = unit_id)) or exists (select 1 from public.unit_members um where um.unit_id = pets.unit_id and um.profile_id = auth.uid()));
create policy "pets_write" on public.pets for all
    using (exists (select 1 from public.unit_members um where um.unit_id = pets.unit_id and um.profile_id = auth.uid()) or public.is_building_admin((select building_id from public.units where id = unit_id)))
    with check (exists (select 1 from public.unit_members um where um.unit_id = pets.unit_id and um.profile_id = auth.uid()) or public.is_building_admin((select building_id from public.units where id = unit_id)));

create policy "rental_agreements_select" on public.rental_agreements for select
    using (public.is_building_admin((select building_id from public.units where id = unit_id)) or exists (select 1 from public.unit_members um where um.unit_id = rental_agreements.unit_id and um.profile_id = auth.uid()));
create policy "rental_agreements_write" on public.rental_agreements for all
    using (exists (select 1 from public.unit_members um where um.unit_id = rental_agreements.unit_id and um.profile_id = auth.uid()) or public.is_building_admin((select building_id from public.units where id = unit_id)))
    with check (exists (select 1 from public.unit_members um where um.unit_id = rental_agreements.unit_id and um.profile_id = auth.uid()) or public.is_building_admin((select building_id from public.units where id = unit_id)));

-- ========== Realtime ==========
alter publication supabase_realtime add table public.payments;
alter publication supabase_realtime add table public.notice_responses;

-- ========== Seed: UPI payee for the sample building ==========
update public.buildings
set settings = settings || '{"upi_vpa": "sunrise.residency@examplebank", "upi_payee_name": "Sunrise Residency Society"}'::jsonb
where id = '00000000-0000-0000-0000-000000000001';
