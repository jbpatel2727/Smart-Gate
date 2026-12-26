-- Third occurrence of the same gap closed by 0044/0045: message.html's
-- "Chat & Calls" contact list queries building_members directly, filtered to
-- guard/admin/committee, so a resident can find who to call -- but
-- building_members_select only ever allowed a caller to see their OWN row or
-- (if admin) any row. A plain owner/tenant saw "No contacts yet" always,
-- even with a guard on shift and an admin in the building. Confirmed in
-- smartgate-qa-test: Owner Shah saw zero contacts despite Guard Singh and
-- Admin Patel both being approved members of Demo Residency.
--
-- Uses my_building_ids() (security definer, same pattern as 0044/0045) rather
-- than a raw self-referential subquery on building_members, to avoid the
-- exact recursion pitfall 0017 already fixed once for unit_members.
create policy building_members_select_peer on public.building_members for select
    using (status = 'approved' and building_id in (select my_building_ids()));
