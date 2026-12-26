-- CRITICAL bug found during QA (TEST-REPORT.md, section 7 adversarial test
-- "guard tries to approve a visitor alone"). visits_update_guard_admin let a
-- guard UPDATE any visit in their building to ANY valid next status with no
-- restriction on which transition — meaning a guard could call
-- `update visits set status='approved' where id=...` directly via the API and
-- approve their own visitor, with nothing in RLS stopping them. The status
-- state-machine trigger only checks that pending->approved is a structurally
-- valid transition, never WHO is allowed to make it. Verified: reproduced
-- (guard flips a pending visit straight to approved), fixed, reproduced again
-- post-fix (same update now affects 0 rows / is rejected), confirmed admins
-- and guards still keep their legitimate actions (entry/exit).
drop policy "visits_update_guard_admin" on public.visits;

-- Admins keep full override power (e.g. manually fixing a stuck visit) — not
-- in scope for this bug, no restriction needed there.
create policy "visits_update_admin" on public.visits for update
    using (public.is_building_admin(building_id))
    with check (public.is_building_admin(building_id));

-- Guards may only act AFTER a decision has already been made (Allow Entry,
-- Exit) or expire a stale pending request — never make the
-- approve/reject/leave_at_gate decision itself. That decision belongs
-- exclusively to the resident (visits_update_unit_member_respond).
create policy "visits_update_guard" on public.visits for update
    using (
        public.my_role_in_building(building_id) = 'guard'
        and status in ('approved', 'leave_at_gate', 'inside', 'pending')
    )
    with check (
        public.my_role_in_building(building_id) = 'guard'
        and status in ('inside', 'exited', 'expired')
    );
