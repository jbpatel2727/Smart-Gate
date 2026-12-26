-- Found during the full-table audit. event_bookings_insert only checked
-- profile_id = auth.uid(), never that unit_id was actually the caller's own
-- unit — verified: Tenant Mehta booked an event and attributed it to A-101
-- (a unit they have no connection to). event_bookings_select is
-- intentionally public to all approved building members (a "who's
-- attending" list, per the Phase 7 design), so a forged unit_id would
-- misattribute attendance in a list everyone in the building can see.
-- Verified: reproduced, fixed, reproduced again post-fix (rejected),
-- confirmed booking under the caller's own unit still works.
drop policy "event_bookings_insert" on public.event_bookings;
create policy "event_bookings_insert" on public.event_bookings for insert
    with check (
        profile_id = auth.uid()
        and (unit_id is null or unit_id in (select public.my_unit_ids()))
    );
