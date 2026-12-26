-- Bug found during QA (section 6: bill payment confirmation flow). The core
-- guarantee the spec calls out — "submitting a payment reference must NOT
-- mark the bill as paid" — does hold: nothing auto-syncs bills.status from
-- payments.status, only the admin's own separate, RLS-gated bills.update call
-- does that (confirmed empirically: a resident inserting an already-'confirmed'
-- payment leaves the bill's status at 'unpaid'). But payments_insert placed no
-- restriction on the status/confirmed_by/confirmed_at columns, so a resident
-- could still forge a fraudulent "confirmed, confirmed by me" payment record
-- that would mislead anyone reviewing the payment audit trail, even though it
-- can't flip the bill itself. Same pattern as the visits insert fix (0019):
-- a self-service insert should only ever be allowed to start in its one
-- legitimate initial state. Verified: reproduced (resident inserts a
-- self-confirmed payment), fixed, reproduced again post-fix (rejected),
-- confirmed the normal pending-payment submission still works.
drop policy "payments_insert" on public.payments;
create policy "payments_insert" on public.payments for insert
    with check (
        submitted_by = auth.uid()
        and status = 'pending'
        and confirmed_by is null
        and confirmed_at is null
        and exists (select 1 from public.bills b join public.unit_members um on um.unit_id = b.unit_id where b.id = bill_id and um.profile_id = auth.uid())
    );
