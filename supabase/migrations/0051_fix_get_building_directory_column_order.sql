-- 0050's get_building_directory declared returns table(..., phone text, role
-- text, ...) but the select list put bm.role in the phone position and the
-- phone CASE expression in the role position -- Postgres matched them up
-- positionally, so every row came back with phone='landlord'/'tenant'/...
-- and role=null. Confirmed in smartgate-qa-test: Owner Shah's directory call
-- returned phone:"landlord" for his own row instead of his actual number.
create or replace function public.get_building_directory(p_building_id uuid)
returns table(
    profile_id uuid, full_name text, phone text, role text, relation text,
    block_id uuid, block_name text, unit_label text, unit_number text
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_caller_role text;
begin
    v_caller_role := public.my_role_in_building(p_building_id);
    if v_caller_role is null or v_caller_role = 'vendor' then
        return;
    end if;

    return query
    select p.id, p.full_name,
        case when public.profile_phone_visible(p.id, p_building_id) then p.phone else null end,
        bm.role,
        um.relation, bl.id, bl.name, u.label, u.number
    from public.unit_members um
    join public.units u on u.id = um.unit_id and u.building_id = p_building_id
    left join public.blocks bl on bl.id = u.block_id
    join public.profiles p on p.id = um.profile_id
    join public.building_members bm on bm.profile_id = p.id and bm.building_id = p_building_id and bm.status = 'approved'
    where bm.role <> 'vendor';
end;
$$;
