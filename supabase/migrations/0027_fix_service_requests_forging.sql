-- Found during the full-table audit requested by the user. Two separate bugs,
-- same root causes as the visits bugs already fixed:
-- 1. service_requests_insert placed no restriction on status — a resident
--    could insert a brand-new request already at status='completed' or
--    'confirmed', skipping the entire workflow (same class as 0019/0024).
-- 2. service_requests_update_vendor / update_creator had no column
--    restriction at all — verified: a vendor could rate THEMSELVES 5 stars
--    and reassign the ticket's unit_id to a completely unrelated unit in the
--    same single UPDATE. cost, vendor_id, building_id, description, priority
--    were equally exposed.
--
-- Also fixes a 6th instance of the recursion bug class (0017/0021):
-- service_requests_select referenced vendors directly, and vendors_select
-- referenced service_requests right back — the same 2-table RLS cycle as
-- units<->unit_members, masked the same way (no seed data ever created a
-- vendor profile_id link, so the cycle never actually got exercised before
-- this test's fixture did). Fixed via is_my_vendor_request(), a
-- SECURITY DEFINER wrapper that bypasses vendors' RLS internally.
--
-- Verified: reproduced (vendor rates self + hijacks unit_id in one update),
-- fixed, reproduced again post-fix (rejected), confirmed legitimate vendor
-- status progression and creator confirm/rate/reopen both still work.
--
-- Fix: insert restricted to status='open'. A trigger (same pattern as
-- 0021/0023 — column grants can't distinguish admin vs. self-service when
-- both share the authenticated role) now restricts the vendor path to
-- status/timestamp/cost progression fields only, and the creator path to
-- confirm/reopen fields only. Admins remain fully unrestricted.
drop policy "service_requests_insert" on public.service_requests;
create policy "service_requests_insert" on public.service_requests for insert
    with check (
        created_by = auth.uid()
        and status = 'open'
        and (building_id in (select public.my_building_ids()) or public.is_building_admin(building_id))
    );

create function public.is_my_vendor_request(p_vendor_id uuid)
returns boolean
language sql
security definer set search_path = public
stable
as $$
    select exists (select 1 from public.vendors where id = p_vendor_id and profile_id = auth.uid());
$$;
revoke execute on function public.is_my_vendor_request(uuid) from public, anon;
grant execute on function public.is_my_vendor_request(uuid) to authenticated;

drop policy "service_requests_select" on public.service_requests;
create policy "service_requests_select" on public.service_requests for select
    using (
        public.is_building_admin(building_id)
        or created_by = auth.uid()
        or public.is_my_vendor_request(vendor_id)
        or (unit_id is not null and unit_id in (select public.my_unit_ids()))
        or (unit_id is null and building_id in (select public.my_building_ids()))
    );

drop policy "service_requests_update_vendor" on public.service_requests;
create policy "service_requests_update_vendor" on public.service_requests for update
    using (public.is_my_vendor_request(vendor_id))
    with check (public.is_my_vendor_request(vendor_id));

create function public.enforce_service_request_update_scope()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
    if public.is_building_admin(old.building_id) then
        return new;
    end if;

    if public.is_my_vendor_request(old.vendor_id) then
        if new.building_id is distinct from old.building_id
           or new.unit_id is distinct from old.unit_id
           or new.vendor_id is distinct from old.vendor_id
           or new.created_by is distinct from old.created_by
           or new.assigned_by is distinct from old.assigned_by
           or new.assigned_at is distinct from old.assigned_at
           or new.description is distinct from old.description
           or new.priority is distinct from old.priority
           or new.category_id is distinct from old.category_id
           or new.rating is distinct from old.rating
           or new.rating_comment is distinct from old.rating_comment
           or new.confirmed_at is distinct from old.confirmed_at
           or new.reopened_count is distinct from old.reopened_count
        then
            raise exception 'A vendor may only update status/timestamp/cost progression fields';
        end if;
        return new;
    end if;

    if old.created_by = auth.uid() then
        if new.building_id is distinct from old.building_id
           or new.unit_id is distinct from old.unit_id
           or new.vendor_id is distinct from old.vendor_id
           or new.created_by is distinct from old.created_by
           or new.assigned_by is distinct from old.assigned_by
           or new.assigned_at is distinct from old.assigned_at
           or new.description is distinct from old.description
           or new.priority is distinct from old.priority
           or new.category_id is distinct from old.category_id
           or new.cost is distinct from old.cost
           or new.accepted_at is distinct from old.accepted_at
           or new.on_the_way_at is distinct from old.on_the_way_at
           or new.in_progress_at is distinct from old.in_progress_at
           or new.completed_at is distinct from old.completed_at
        then
            raise exception 'The creator may only confirm or reopen a completed request';
        end if;
        return new;
    end if;

    return new;
end;
$$;

create trigger trg_service_request_update_scope
    before update on public.service_requests
    for each row execute function public.enforce_service_request_update_scope();

revoke execute on function public.enforce_service_request_update_scope() from public, anon, authenticated;
