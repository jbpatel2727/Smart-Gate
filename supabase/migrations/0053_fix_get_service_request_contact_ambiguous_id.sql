-- returns table(id uuid, ...) makes `id` an OUT parameter visible for the
-- whole function body, so the unqualified `where id = p_service_request_id`
-- against service_requests was ambiguous between that OUT parameter and
-- service_requests.id -- confirmed in smartgate-qa-test: Vendor Kumar calling
-- get_service_request_contact got a 400 "column reference \"id\" is
-- ambiguous" instead of the job's contact.
create or replace function public.get_service_request_contact(p_service_request_id uuid)
returns table(id uuid, full_name text, phone text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_sr record; v_allowed boolean; v_is_vendor boolean; v_is_creator boolean;
begin
    select * into v_sr from public.service_requests sr where sr.id = p_service_request_id;
    if not found then return; end if;

    v_is_creator := (v_sr.created_by = auth.uid());
    v_is_vendor := exists (select 1 from public.vendors v where v.id = v_sr.vendor_id and v.profile_id = auth.uid());

    v_allowed := public.is_building_admin(v_sr.building_id)
        or v_is_creator
        or v_is_vendor
        or (v_sr.unit_id is not null and exists (select 1 from public.unit_members um where um.unit_id = v_sr.unit_id and um.profile_id = auth.uid()))
        or (v_sr.unit_id is null and v_sr.building_id in (select public.my_building_ids()));
    if not v_allowed then return; end if;

    return query
    select p.id, p.full_name,
        case when public.is_building_admin(v_sr.building_id) or v_is_creator or v_is_vendor
             then p.phone else null end
    from public.profiles p where p.id = v_sr.created_by;
end;
$$;
