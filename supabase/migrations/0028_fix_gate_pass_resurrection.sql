-- Found during the full-table audit. gate_passes_update let the creator (or
-- a guard) update ANY column with no restriction, including status and
-- uses_count — verified: a resident "resurrected" their own already-used,
-- already-expired one-time gate pass (status back to 'active', uses_count
-- reset to 0, valid_until extended), completely undermining one-time-use
-- pre-approval codes. Redemption itself already moved server-side into
-- create_preapproved_visit() (0024), which is SECURITY DEFINER and bypasses
-- this policy entirely, so guards no longer need direct UPDATE rights here
-- at all — the only legitimate self-service action left is a resident
-- revoking their own still-active pass (visitor.html's "Revoke" button).
-- Verified: reproduced, fixed, reproduced again post-fix (resurrection
-- attempt now affects 0 rows), confirmed revoke still works.
drop policy "gate_passes_update" on public.gate_passes;
create policy "gate_passes_update" on public.gate_passes for update
    using (
        public.is_building_admin(building_id)
        or (created_by = auth.uid() and status = 'active')
    )
    with check (
        public.is_building_admin(building_id)
        or (created_by = auth.uid() and status = 'revoked')
    );
