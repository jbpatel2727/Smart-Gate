-- MEDIUM, reported directly by the user. visit_approvals_insert (0005) only
-- checked profile_id = auth.uid() and unit membership -- it never restricted
-- the method/recorded_by/approver_name columns added in 0034. A resident
-- approving their own visit through the normal app flow could set
-- method='phone', recorded_by=<anyone>, approver_name='<anything>' on their
-- own insert, forging a fake phone-approval record for a decision they
-- actually made themselves in the app. A real phone approval may only ever
-- come from approve_visit_by_phone(), which is SECURITY DEFINER and bypasses
-- this policy entirely, so a direct client insert should never be allowed to
-- set these three columns to anything but the plain in-app defaults.
drop policy "visit_approvals_insert" on public.visit_approvals;
create policy "visit_approvals_insert" on public.visit_approvals for insert
    with check (
        profile_id = auth.uid()
        and method = 'app'
        and recorded_by is null
        and approver_name is null
        and exists (
            select 1 from public.visits v
            join public.unit_members um on um.unit_id = v.unit_id
            where v.id = visit_id and um.profile_id = auth.uid()
        )
    );
