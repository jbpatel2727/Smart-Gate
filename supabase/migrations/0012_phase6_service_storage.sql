-- Private Storage bucket for service-request photos (complaint photos and the
-- vendor's completion photo). Path convention: "<service_request_id>/<file>.jpg".
insert into storage.buckets (id, name, public)
values ('service-photos', 'service-photos', false)
on conflict (id) do nothing;

create policy "service_photos_insert" on storage.objects for insert
    with check (
        bucket_id = 'service-photos'
        and exists (
            select 1 from public.service_requests sr
            where sr.id = ((storage.foldername(name))[1])::uuid
              and (
                  public.is_building_admin(sr.building_id)
                  or sr.created_by = auth.uid()
                  or exists (select 1 from public.vendors v where v.id = sr.vendor_id and v.profile_id = auth.uid())
              )
        )
    );

create policy "service_photos_select" on storage.objects for select
    using (
        bucket_id = 'service-photos'
        and exists (
            select 1 from public.service_requests sr
            where sr.id = ((storage.foldername(name))[1])::uuid
              and (
                  public.is_building_admin(sr.building_id)
                  or sr.created_by = auth.uid()
                  or exists (select 1 from public.vendors v where v.id = sr.vendor_id and v.profile_id = auth.uid())
                  or (sr.unit_id is not null and exists (select 1 from public.unit_members um where um.unit_id = sr.unit_id and um.profile_id = auth.uid()))
                  or (sr.unit_id is null and sr.building_id in (select public.my_building_ids()))
              )
        )
    );
