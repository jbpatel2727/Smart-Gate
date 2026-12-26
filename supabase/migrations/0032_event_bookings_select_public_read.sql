-- Captures a fix that was applied directly to the live `smartgate` project
-- (migration `phase7_event_bookings_public_select_fix`, applied 2026-12-19)
-- without ever being written to a local migration file. Confirmed intentional
-- by the user: event_bookings_select originally (0014) only let a booking's
-- own profile or a building admin see it. This widens it to a building-wide
-- "who's attending" list — any approved member of the event's building can
-- see any booking for it, not just admins. Confirmed by the user not to
-- conflict with any of 0015-0031 (it only touches SELECT; the INSERT-side
-- unit_id forgery fixed in 0031 is a separate policy).
--
-- This migration is written to keep the local migration history matching
-- live's actual schema history. It is also applied to smartgate-qa-test for
-- parity, but on the LIVE project this exact change already exists under a
-- different migration name/version and must be marked as already-applied
-- (not re-run) when live is finally migrated — see the live migration plan.
drop policy "event_bookings_select" on public.event_bookings;
create policy "event_bookings_select" on public.event_bookings for select
    using (profile_id = auth.uid() or exists (select 1 from public.events e
        where e.id = event_id and e.building_id in (select public.my_building_ids())));
