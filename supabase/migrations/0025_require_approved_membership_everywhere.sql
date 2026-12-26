-- HIGH bug, reported directly by the user: my_unit_ids() and every policy
-- that queried unit_members directly checked only "does a unit_members row
-- exist for this profile" — never whether that profile's building_members
-- row is still 'approved'. If an admin rejected or removed a member (flipped
-- building_members.status away from 'approved'), their separate unit_members
-- row was untouched, so they kept full access to that unit's visits, bills,
-- daily help, gate passes, family members, pets, rental agreements, vehicles,
-- SOS alerts, service requests, and more — everywhere access was scoped
-- through unit_members — with no actual building membership at all. Verified:
-- reproduced (reject Tenant Mehta's building_members row, confirm their
-- unit_members row is untouched, confirm they could still see a visit on
-- their unit before the fix), fixed, reproduced again post-fix (visit no
-- longer visible the instant building_members flips to 'rejected').
--
-- Fix: my_unit_ids() (already SECURITY DEFINER) now also requires an
-- approved building_members row for the unit's building. Every policy below
-- that previously ran its own "exists (select 1 from unit_members um where
-- um.unit_id = X and um.profile_id = auth.uid())" is rewritten to
-- "X in (select my_unit_ids())" instead, so the approval check applies
-- everywhere uniformly through one function, not duplicated (and easy to
-- miss) in 24 separate policies.

create or replace function public.my_unit_ids()
returns setof uuid
language sql
security definer set search_path = public
stable
as $$
    select um.unit_id
    from public.unit_members um
    join public.units u on u.id = um.unit_id
    where um.profile_id = auth.uid()
      and exists (
          select 1 from public.building_members bm
          where bm.building_id = u.building_id and bm.profile_id = auth.uid() and bm.status = 'approved'
      );
$$;

-- ========== unit_members itself ==========
-- The old "profile_id = auth.uid()" branch let a user see their OWN row
-- unconditionally, bypassing the approval check entirely — removed; a
-- removed member's own unit_members row is no longer visible to them either,
-- which is correct (my_unit_ids() already defines "my unit" as approved
-- membership, so this is no longer a separate, weaker definition).
drop policy "unit_members_select" on public.unit_members;
create policy "unit_members_select" on public.unit_members for select
    using (
        unit_id in (select public.my_unit_ids())
        or exists (select 1 from public.units u where u.id = unit_members.unit_id and public.is_building_admin(u.building_id))
    );

drop policy "unit_members_update_self" on public.unit_members;
create policy "unit_members_update_self" on public.unit_members for update
    using (profile_id = auth.uid() and unit_id in (select public.my_unit_ids()))
    with check (profile_id = auth.uid() and unit_id in (select public.my_unit_ids()));

-- ========== bills ==========
drop policy "bills_select" on public.bills;
create policy "bills_select" on public.bills for select
    using (public.is_building_admin(building_id) or unit_id in (select public.my_unit_ids()));

-- ========== daily_help ==========
drop policy "daily_help_select" on public.daily_help;
create policy "daily_help_select" on public.daily_help for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or unit_id in (select public.my_unit_ids())
    );
drop policy "daily_help_write" on public.daily_help;
create policy "daily_help_write" on public.daily_help for all
    using (public.is_building_admin(building_id) or unit_id in (select public.my_unit_ids()))
    with check (public.is_building_admin(building_id) or unit_id in (select public.my_unit_ids()));

-- ========== delivery_preapprovals ==========
drop policy "delivery_preapprovals_insert" on public.delivery_preapprovals;
create policy "delivery_preapprovals_insert" on public.delivery_preapprovals for insert
    with check (created_by = auth.uid() and unit_id in (select public.my_unit_ids()));
drop policy "delivery_preapprovals_select" on public.delivery_preapprovals;
create policy "delivery_preapprovals_select" on public.delivery_preapprovals for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or unit_id in (select public.my_unit_ids())
    );

-- ========== family_members ==========
drop policy "family_members_select" on public.family_members;
create policy "family_members_select" on public.family_members for select
    using (
        public.is_building_admin((select building_id from public.units where id = unit_id))
        or unit_id in (select public.my_unit_ids())
    );
drop policy "family_members_write" on public.family_members;
create policy "family_members_write" on public.family_members for all
    using (
        unit_id in (select public.my_unit_ids())
        or public.is_building_admin((select building_id from public.units where id = unit_id))
    )
    with check (
        unit_id in (select public.my_unit_ids())
        or public.is_building_admin((select building_id from public.units where id = unit_id))
    );

-- ========== gate_passes ==========
drop policy "gate_passes_insert" on public.gate_passes;
create policy "gate_passes_insert" on public.gate_passes for insert
    with check (
        created_by = auth.uid()
        and (public.is_building_admin(building_id) or unit_id in (select public.my_unit_ids()))
    );
drop policy "gate_passes_select" on public.gate_passes;
create policy "gate_passes_select" on public.gate_passes for select
    using (
        created_by = auth.uid()
        or public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or unit_id in (select public.my_unit_ids())
    );

-- ========== notice_responses ==========
drop policy "notice_responses_insert" on public.notice_responses;
create policy "notice_responses_insert" on public.notice_responses for insert
    with check (
        profile_id = auth.uid()
        and (unit_id is null or unit_id in (select public.my_unit_ids()))
    );

-- ========== payments ==========
drop policy "payments_insert" on public.payments;
create policy "payments_insert" on public.payments for insert
    with check (
        submitted_by = auth.uid()
        and status = 'pending'
        and confirmed_by is null
        and confirmed_at is null
        and exists (select 1 from public.bills b where b.id = bill_id and b.unit_id in (select public.my_unit_ids()))
    );
drop policy "payments_select" on public.payments;
create policy "payments_select" on public.payments for select
    using (
        submitted_by = auth.uid()
        or exists (
            select 1 from public.bills b
            where b.id = bill_id and (public.is_building_admin(b.building_id) or b.unit_id in (select public.my_unit_ids()))
        )
    );

-- ========== pets ==========
drop policy "pets_select" on public.pets;
create policy "pets_select" on public.pets for select
    using (
        public.is_building_admin((select building_id from public.units where id = unit_id))
        or unit_id in (select public.my_unit_ids())
    );
drop policy "pets_write" on public.pets;
create policy "pets_write" on public.pets for all
    using (
        unit_id in (select public.my_unit_ids())
        or public.is_building_admin((select building_id from public.units where id = unit_id))
    )
    with check (
        unit_id in (select public.my_unit_ids())
        or public.is_building_admin((select building_id from public.units where id = unit_id))
    );

-- ========== rental_agreements ==========
drop policy "rental_agreements_select" on public.rental_agreements;
create policy "rental_agreements_select" on public.rental_agreements for select
    using (
        public.is_building_admin((select building_id from public.units where id = unit_id))
        or unit_id in (select public.my_unit_ids())
    );
drop policy "rental_agreements_write" on public.rental_agreements;
create policy "rental_agreements_write" on public.rental_agreements for all
    using (
        unit_id in (select public.my_unit_ids())
        or public.is_building_admin((select building_id from public.units where id = unit_id))
    )
    with check (
        unit_id in (select public.my_unit_ids())
        or public.is_building_admin((select building_id from public.units where id = unit_id))
    );

-- ========== service_requests / service_updates / vendors ==========
drop policy "service_requests_select" on public.service_requests;
create policy "service_requests_select" on public.service_requests for select
    using (
        public.is_building_admin(building_id)
        or created_by = auth.uid()
        or exists (select 1 from public.vendors v where v.id = vendor_id and v.profile_id = auth.uid())
        or (unit_id is not null and unit_id in (select public.my_unit_ids()))
        or (unit_id is null and building_id in (select public.my_building_ids()))
    );

drop policy "service_updates_insert" on public.service_updates;
create policy "service_updates_insert" on public.service_updates for insert
    with check (
        actor_id = auth.uid()
        and exists (
            select 1 from public.service_requests sr where sr.id = service_request_id and (
                public.is_building_admin(sr.building_id)
                or sr.created_by = auth.uid()
                or exists (select 1 from public.vendors v where v.id = sr.vendor_id and v.profile_id = auth.uid())
                or (sr.unit_id is not null and sr.unit_id in (select public.my_unit_ids()))
            )
        )
    );
drop policy "service_updates_select" on public.service_updates;
create policy "service_updates_select" on public.service_updates for select
    using (exists (
        select 1 from public.service_requests sr where sr.id = service_request_id and (
            public.is_building_admin(sr.building_id)
            or sr.created_by = auth.uid()
            or exists (select 1 from public.vendors v where v.id = sr.vendor_id and v.profile_id = auth.uid())
            or (sr.unit_id is not null and sr.unit_id in (select public.my_unit_ids()))
            or (sr.unit_id is null and sr.building_id in (select public.my_building_ids()))
        )
    ));

drop policy "vendors_select" on public.vendors;
create policy "vendors_select" on public.vendors for select
    using (
        public.is_building_admin(building_id)
        or profile_id = auth.uid()
        or exists (
            select 1 from public.service_requests sr
            where sr.vendor_id = vendors.id
              and (
                  sr.created_by = auth.uid()
                  or (sr.unit_id is not null and sr.unit_id in (select public.my_unit_ids()))
              )
        )
    );

-- ========== sos_alerts ==========
drop policy "sos_alerts_insert" on public.sos_alerts;
create policy "sos_alerts_insert" on public.sos_alerts for insert
    with check (raised_by = auth.uid() and unit_id in (select public.my_unit_ids()));
drop policy "sos_alerts_select" on public.sos_alerts;
create policy "sos_alerts_select" on public.sos_alerts for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or unit_id in (select public.my_unit_ids())
    );

-- ========== vehicles ==========
drop policy "vehicles_insert" on public.vehicles;
create policy "vehicles_insert" on public.vehicles for insert
    with check (
        (profile_id = auth.uid() and unit_id in (select public.my_unit_ids()))
        or public.is_building_admin(building_id)
    );
drop policy "vehicles_select" on public.vehicles;
create policy "vehicles_select" on public.vehicles for select
    using (
        profile_id = auth.uid()
        or unit_id in (select public.my_unit_ids())
        or public.is_building_admin(building_id)
    );

-- ========== visit_approvals / visit_events / visits ==========
drop policy "visit_approvals_insert" on public.visit_approvals;
create policy "visit_approvals_insert" on public.visit_approvals for insert
    with check (
        profile_id = auth.uid()
        and exists (select 1 from public.visits v where v.id = visit_id and v.unit_id in (select public.my_unit_ids()))
    );
drop policy "visit_approvals_select" on public.visit_approvals;
create policy "visit_approvals_select" on public.visit_approvals for select
    using (
        exists (
            select 1 from public.visits v
            where v.id = visit_id and (
                public.is_building_admin(v.building_id)
                or public.my_role_in_building(v.building_id) = 'guard'
                or v.unit_id in (select public.my_unit_ids())
            )
        )
    );

drop policy "visit_events_insert" on public.visit_events;
create policy "visit_events_insert" on public.visit_events for insert
    with check (
        actor_id = auth.uid()
        and exists (
            select 1 from public.visits v
            where v.id = visit_id and (
                public.is_building_admin(v.building_id)
                or public.my_role_in_building(v.building_id) = 'guard'
                or v.unit_id in (select public.my_unit_ids())
            )
        )
    );
drop policy "visit_events_select" on public.visit_events;
create policy "visit_events_select" on public.visit_events for select
    using (
        exists (
            select 1 from public.visits v
            where v.id = visit_id and (
                public.is_building_admin(v.building_id)
                or public.my_role_in_building(v.building_id) = 'guard'
                or v.unit_id in (select public.my_unit_ids())
            )
        )
    );

drop policy "visits_select" on public.visits;
create policy "visits_select" on public.visits for select
    using (
        public.is_building_admin(building_id)
        or public.my_role_in_building(building_id) = 'guard'
        or unit_id in (select public.my_unit_ids())
    );

drop policy "visits_update_unit_member_respond" on public.visits;
create policy "visits_update_unit_member_respond" on public.visits for update
    using (status = 'pending' and unit_id in (select public.my_unit_ids()))
    with check (unit_id in (select public.my_unit_ids()));
