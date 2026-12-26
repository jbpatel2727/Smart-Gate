-- Phase 2 gap found while wiring member.html/chat.html to the DB: the Phase 1
-- profiles policies only let you see your OWN profile, or (if you're an admin)
-- profiles of people in your building. A regular resident querying the member
-- directory would get every OTHER member's profile embed as null — the directory
-- would render with blank names for everyone but themselves, and chat.html
-- couldn't look up who it's chatting with.
--
-- Fix: any two approved members of the same building can see each other's basic
-- profile (name/phone) — this is exactly what a member directory needs, and
-- matches section 7/12 (one members table, visible across the building).
create policy "profiles_select_building_peers" on public.profiles for select
    using (
        exists (
            select 1 from public.building_members bm1
            join public.building_members bm2 on bm1.building_id = bm2.building_id
            where bm1.profile_id = auth.uid() and bm1.status = 'approved'
              and bm2.profile_id = public.profiles.id and bm2.status = 'approved'
        )
    );
