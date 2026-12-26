-- notify_unit_on_phone_approval() and seed_default_building_refs() are only
-- ever meant to be called from triggers/setup code, never directly by a
-- client -- confirmed both still had the default PUBLIC execute grant plus
-- explicit grants to anon/authenticated left over from creation. is_building_peer()
-- is legitimately used by authenticated callers (get_profile_contact and friends)
-- but anon has no auth.uid() context, so its anon grant is dead, exploitable
-- surface rather than a feature. normalize_phone() had no search_path pinned
-- at all, leaving it open to the same schema-shadowing risk every other
-- SECURITY DEFINER/trusted function in this codebase already guards against.
revoke execute on function public.notify_unit_on_phone_approval() from public, anon, authenticated;
revoke execute on function public.seed_default_building_refs() from public, anon, authenticated;
revoke execute on function public.is_building_peer(uuid) from anon;
alter function public.normalize_phone(text) set search_path = public;
