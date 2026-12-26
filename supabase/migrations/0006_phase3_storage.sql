-- Private Storage bucket for visitor photos (section 14: never public, opened
-- only through short-lived signed links). Path convention is
-- "<building_id>/<visit_id>.jpg" so a single policy can scope access per building
-- just by reading the first path segment.
insert into storage.buckets (id, name, public)
values ('visitor-photos', 'visitor-photos', false)
on conflict (id) do nothing;

create policy "visitor_photos_insert" on storage.objects for insert
    with check (
        bucket_id = 'visitor-photos'
        and (
            public.is_building_admin(((storage.foldername(name))[1])::uuid)
            or public.my_role_in_building(((storage.foldername(name))[1])::uuid) = 'guard'
        )
    );

-- Mirrors visits_select exactly (by pulling the visit id back out of the
-- filename) rather than just checking building membership, so someone in a
-- different unit of the same building still can't fetch another unit's visitor
-- photo. createSignedUrl itself is what keeps the actual link short-lived — this
-- policy only gates who is allowed to ask for one.
create policy "visitor_photos_select" on storage.objects for select
    using (
        bucket_id = 'visitor-photos'
        and exists (
            select 1 from public.visits v
            where v.id = split_part(storage.filename(name), '.', 1)::uuid
              and (
                  public.is_building_admin(v.building_id)
                  or public.my_role_in_building(v.building_id) = 'guard'
                  or exists (select 1 from public.unit_members um where um.unit_id = v.unit_id and um.profile_id = auth.uid())
              )
        )
    );
