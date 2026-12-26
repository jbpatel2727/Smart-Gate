-- Fourth occurrence of the same gap closed by 0044/0045/0046: message.html's
-- "CALL GATE" button checks whether any guard is currently on shift via a
-- direct guard_shifts query, so every resident can see "No guard currently
-- clocked in" correctly -- but guard_shifts_select only ever allowed admins
-- and guards themselves to read it, so every resident always saw the
-- fallback message regardless of actual shift status. Confirmed in
-- smartgate-qa-test: Guard Singh had an open shift (shift_end IS NULL), but
-- Owner Shah's Chat & Calls screen still said no guard was on duty.
-- Shift start/end times aren't sensitive to the building's own residents
-- (it's exactly the "is someone there right now" signal the feature needs),
-- so this widens read access the same way the three fixes before it did.
create policy guard_shifts_select_peer on public.guard_shifts for select
    using (building_id in (select my_building_ids()));
