-- CRITICAL bug found during QA, more severe than 0018's fix: the status
-- state-machine trigger only fires "before UPDATE of status" — it never fires
-- on INSERT at all. Combined with visits_insert_guard placing no restriction
-- on the status column, a guard could INSERT a brand-new visit already at
-- status='inside' (or 'exited', 'approved', anything), complete with a
-- fabricated entry_at/entry_by, with zero resident notification or approval
-- at any point — not just bypassing approval on an existing visit (0018), but
-- fabricating an entire already-completed, unsupervised entry from nothing.
-- Verified: reproduced (guard inserts a visit pre-set to 'inside'), fixed,
-- reproduced again post-fix (same insert now rejected), confirmed the normal
-- pending-visit insert path still works.
--
-- Fix: a new visit may only ever be created as 'pending' (the normal case) or
-- 'approved' (the standing-approval fast paths this app already uses — gate
-- pass / daily help / delivery pre-approval) — matching exactly the two
-- values guard-entry.html's own client code ever sends. Every other status
-- is only reachable later, through an UPDATE, which the status-transition
-- trigger and the 0018 policy fix both already govern correctly.
--
-- Disclosed follow-up (not fixed here, smaller blast radius): a compromised
-- guard session could still insert a visit pre-set to 'approved' without a
-- real backing gate pass/daily-help/delivery-preapproval record — this would
-- show up as a normal approved visit in every report and audit trail (unlike
-- the fabricated-inside/exited case this fix closes), so the residual risk is
-- bounded to "an approved-looking record exists that no resident actually
-- approved," not an invisible, already-completed entry.
drop policy "visits_insert_guard" on public.visits;
create policy "visits_insert_guard" on public.visits for insert
    with check (
        created_by = auth.uid()
        and (public.is_building_admin(building_id) or public.my_role_in_building(building_id) = 'guard')
        and status in ('pending', 'approved')
    );
