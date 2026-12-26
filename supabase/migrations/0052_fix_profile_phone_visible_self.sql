-- profile_phone_visible() never special-cased "viewing your own row", so
-- Owner Shah's own phone showed up as null in his own get_building_directory
-- listing (his role is 'landlord', share_phone defaults off, and he isn't
-- admin/committee/guard to himself) -- not a leak, but a real usability bug:
-- a person must always be able to see their own number in the directory.
create or replace function public.profile_phone_visible(p_viewee_id uuid, p_building_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_viewee_role text; v_share boolean; v_viewer_role text;
begin
    if p_viewee_id = auth.uid() then
        return true;
    end if;

    select role into v_viewee_role from public.building_members
        where profile_id = p_viewee_id and building_id = p_building_id and status = 'approved'
        order by case role when 'admin' then 1 when 'committee' then 2 when 'guard' then 3 else 4 end
        limit 1;

    if v_viewee_role in ('admin', 'committee', 'guard') then
        return true;
    end if;

    select share_phone into v_share from public.profiles where id = p_viewee_id;
    if coalesce(v_share, false) then
        return true;
    end if;

    v_viewer_role := public.my_role_in_building(p_building_id);
    return public.is_super_admin() or v_viewer_role in ('admin', 'committee', 'guard');
end;
$$;
