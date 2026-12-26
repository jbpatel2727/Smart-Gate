-- Phase 6: service requests, vendors, scheduled maintenance (section 11).

create table public.service_categories (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    name text not null,
    icon text not null default 'fa-wrench',
    active boolean not null default true,
    sort_order int not null default 0,
    created_at timestamptz not null default now()
);
create index on public.service_categories (building_id);

-- A vendor's own profile_id is set once they sign up and an admin links their
-- account (building_members role='vendor' handles app access; this is which
-- specific vendor record that access maps to — a vendor can exist here before
-- they ever create an account, since admins often add contact info first).
create table public.vendors (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    name text not null,
    phone text,
    categories text[] not null default '{}',
    profile_id uuid references public.profiles(id),
    active boolean not null default true,
    created_at timestamptz not null default now()
);
create index on public.vendors (building_id);
create index on public.vendors (profile_id);

create table public.service_requests (
    id uuid primary key default gen_random_uuid(),
    ticket_seq bigint generated always as identity,
    building_id uuid not null references public.buildings(id) on delete cascade,
    unit_id uuid references public.units(id) on delete cascade,
    category_id uuid references public.service_categories(id),
    description text not null,
    priority text not null default 'medium' check (priority in ('low', 'medium', 'high', 'urgent')),
    preferred_time timestamptz,
    status text not null default 'open' check (
        status in ('open', 'assigned', 'accepted', 'on_the_way', 'in_progress', 'completed', 'confirmed', 'reopened', 'cancelled')
    ),
    created_by uuid not null references public.profiles(id),
    vendor_id uuid references public.vendors(id),
    assigned_by uuid references public.profiles(id),
    assigned_at timestamptz,
    accepted_at timestamptz,
    on_the_way_at timestamptz,
    in_progress_at timestamptz,
    completed_at timestamptz,
    cost numeric,
    rating int check (rating between 1 and 5),
    rating_comment text,
    confirmed_at timestamptz,
    reopened_count int not null default 0,
    created_at timestamptz not null default now()
);
create index on public.service_requests (building_id, status);
create index on public.service_requests (unit_id);
create index on public.service_requests (vendor_id);

-- Timeline: both status-change log entries and free-text comments, so the
-- ticket's history reads as one chronological thread.
create table public.service_updates (
    id uuid primary key default gen_random_uuid(),
    service_request_id uuid not null references public.service_requests(id) on delete cascade,
    actor_id uuid references public.profiles(id),
    update_type text not null check (update_type in ('status_change', 'comment')),
    status text,
    comment text,
    photo_path text,
    created_at timestamptz not null default now()
);
create index on public.service_updates (service_request_id, created_at);

create table public.maintenance_schedules (
    id uuid primary key default gen_random_uuid(),
    building_id uuid not null references public.buildings(id) on delete cascade,
    equipment_type text not null check (equipment_type in ('lift', 'borewell', 'generator', 'water_tank', 'fire_equipment', 'other')),
    name text not null,
    last_service_date date,
    interval_days int not null default 90,
    next_due_date date not null,
    reminder_days_before int not null default 7,
    notes text,
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.maintenance_schedules (building_id, next_due_date);

create table public.maintenance_logs (
    id uuid primary key default gen_random_uuid(),
    schedule_id uuid not null references public.maintenance_schedules(id) on delete cascade,
    building_id uuid not null references public.buildings(id) on delete cascade,
    serviced_date date not null default current_date,
    cost numeric,
    notes text,
    created_by uuid references public.profiles(id),
    created_at timestamptz not null default now()
);
create index on public.maintenance_logs (schedule_id, serviced_date desc);

-- ========== Status transition guard ==========
create function public.enforce_service_request_transition()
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
        when 'open' then new.status in ('assigned', 'cancelled')
        when 'assigned' then new.status in ('accepted', 'open', 'cancelled')
        when 'accepted' then new.status in ('on_the_way', 'cancelled')
        when 'on_the_way' then new.status in ('in_progress')
        when 'in_progress' then new.status in ('completed')
        when 'completed' then new.status in ('confirmed', 'reopened')
        when 'reopened' then new.status in ('assigned')
        else false
    end;

    if not allowed then
        raise exception 'Invalid service request status transition: % -> %', old.status, new.status;
    end if;

    return new;
end;
$$;

create trigger trg_service_requests_status_transition
    before update of status on public.service_requests
    for each row execute function public.enforce_service_request_transition();

-- ========== Auto gate-pass on vendor assignment ==========
-- "When a visit is scheduled, create a gate pre-approval for that vendor
-- automatically" (section 11). security definer so it can write to gate_passes
-- regardless of which role's UPDATE triggered it (admin assigning a vendor
-- shouldn't need gate_passes insert rights themselves).
create function public.auto_create_vendor_gate_pass()
returns trigger
language plpgsql
security definer set search_path = public
as $$
declare
    v_vendor record;
    v_code text;
begin
    if new.vendor_id is not null and new.unit_id is not null
       and (old.vendor_id is distinct from new.vendor_id) then
        select * into v_vendor from public.vendors where id = new.vendor_id;
        if found and v_vendor.phone is not null then
            v_code := lpad(floor(random() * 1000000)::text, 6, '0');
            insert into public.gate_passes (
                building_id, unit_id, created_by, visitor_name, visitor_phone,
                code, mode, valid_from, valid_until, max_uses
            ) values (
                new.building_id, new.unit_id, coalesce(new.assigned_by, new.created_by), v_vendor.name, v_vendor.phone,
                v_code, 'one_time', now(), coalesce(new.preferred_time, now() + interval '24 hours'), 1
            );
        end if;
    end if;
    return new;
end;
$$;

create trigger trg_auto_vendor_gate_pass
    after update of vendor_id on public.service_requests
    for each row execute function public.auto_create_vendor_gate_pass();

-- ========== RLS ==========

alter table public.service_categories enable row level security;
alter table public.vendors enable row level security;
alter table public.service_requests enable row level security;
alter table public.service_updates enable row level security;
alter table public.maintenance_schedules enable row level security;
alter table public.maintenance_logs enable row level security;

create policy "service_categories_select" on public.service_categories for select
    using (public.is_super_admin() or building_id in (select public.my_building_ids()));
create policy "service_categories_write_admin" on public.service_categories for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

-- Visible to admins, the vendor themselves, and anyone with an active ticket
-- referencing this vendor (so a resident can see who's assigned to their
-- request without being able to browse the whole vendor directory).
create policy "vendors_select" on public.vendors for select
    using (
        public.is_building_admin(building_id)
        or profile_id = auth.uid()
        or exists (
            select 1 from public.service_requests sr
            where sr.vendor_id = vendors.id
              and (
                  sr.created_by = auth.uid()
                  or (sr.unit_id is not null and exists (
                      select 1 from public.unit_members um where um.unit_id = sr.unit_id and um.profile_id = auth.uid()
                  ))
              )
        )
    );
create policy "vendors_write_admin" on public.vendors for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

create policy "service_requests_select" on public.service_requests for select
    using (
        public.is_building_admin(building_id)
        or created_by = auth.uid()
        or exists (select 1 from public.vendors v where v.id = vendor_id and v.profile_id = auth.uid())
        or (unit_id is not null and exists (select 1 from public.unit_members um where um.unit_id = service_requests.unit_id and um.profile_id = auth.uid()))
        or (unit_id is null and building_id in (select public.my_building_ids()))
    );
create policy "service_requests_insert" on public.service_requests for insert
    with check (
        created_by = auth.uid()
        and (building_id in (select public.my_building_ids()) or public.is_building_admin(building_id))
    );
create policy "service_requests_update_admin" on public.service_requests for update
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));
create policy "service_requests_update_vendor" on public.service_requests for update
    using (exists (select 1 from public.vendors v where v.id = vendor_id and v.profile_id = auth.uid()))
    with check (exists (select 1 from public.vendors v where v.id = vendor_id and v.profile_id = auth.uid()));
create policy "service_requests_update_creator" on public.service_requests for update
    using (created_by = auth.uid())
    with check (created_by = auth.uid());

create policy "service_updates_select" on public.service_updates for select
    using (exists (
        select 1 from public.service_requests sr where sr.id = service_request_id and (
            public.is_building_admin(sr.building_id)
            or sr.created_by = auth.uid()
            or exists (select 1 from public.vendors v where v.id = sr.vendor_id and v.profile_id = auth.uid())
            or (sr.unit_id is not null and exists (select 1 from public.unit_members um where um.unit_id = sr.unit_id and um.profile_id = auth.uid()))
            or (sr.unit_id is null and sr.building_id in (select public.my_building_ids()))
        )
    ));
create policy "service_updates_insert" on public.service_updates for insert
    with check (
        actor_id = auth.uid()
        and exists (
            select 1 from public.service_requests sr where sr.id = service_request_id and (
                public.is_building_admin(sr.building_id)
                or sr.created_by = auth.uid()
                or exists (select 1 from public.vendors v where v.id = sr.vendor_id and v.profile_id = auth.uid())
                or (sr.unit_id is not null and exists (select 1 from public.unit_members um where um.unit_id = sr.unit_id and um.profile_id = auth.uid()))
            )
        )
    );

create policy "maintenance_schedules_select" on public.maintenance_schedules for select
    using (building_id in (select public.my_building_ids()) or public.is_super_admin());
create policy "maintenance_schedules_write_admin" on public.maintenance_schedules for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

create policy "maintenance_logs_select" on public.maintenance_logs for select
    using (building_id in (select public.my_building_ids()) or public.is_super_admin());
create policy "maintenance_logs_write_admin" on public.maintenance_logs for all
    using (public.is_building_admin(building_id)) with check (public.is_building_admin(building_id));

-- ========== Realtime ==========
alter publication supabase_realtime add table public.service_requests;
alter publication supabase_realtime add table public.service_updates;
