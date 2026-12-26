-- SmartGate repair: audit forging, photo evidence, phone privacy, QA-only cron URL.
-- Give this file the next free migration number. Safe to run more than once.

-- 1. CRITICAL: anyone, even logged out, could call write_audit_log() and fake history.
--    Cause: Supabase grants EXECUTE on every new function to anon and authenticated
--    directly, so "revoke ... from public" alone does not close it.
do $$
declare f record;
begin
    for f in select oid::regprocedure as sig, proname from pg_proc
             where pronamespace = 'public'::regnamespace and prosecdef loop
        execute format('revoke execute on function %s from public, anon', f.sig);
        if f.proname = 'write_audit_log' or f.proname like 'audit\_%' then
            execute format('revoke execute on function %s from authenticated', f.sig);
        end if;
    end loop;
end $$;
-- New functions start closed. Every later migration must GRANT what the app needs.
alter default privileges in schema public revoke execute on functions from anon, authenticated;
alter default privileges revoke execute on functions from public;

-- 2. HIGH: a guard could create a visit with no photo, or erase the photo later.
--    Only the server cleanup job (service role) may clear a photo.
create or replace function public.enforce_visit_photo() returns trigger
language plpgsql set search_path = public as $$
begin
    if tg_op = 'INSERT' then
        if coalesce(btrim(new.photo_path), '') = '' then
            raise exception 'A visitor photo is required';
        end if;
    elsif new.photo_path is distinct from old.photo_path
          and not (new.photo_path is null and auth.uid() is null and current_user in ('service_role', 'postgres')) then
        raise exception 'The visitor photo cannot be changed or removed';
    end if;
    return new;
end $$;
drop trigger if exists trg_visits_photo_lock on public.visits;
create trigger trg_visits_photo_lock before insert or update on public.visits
    for each row execute function public.enforce_visit_photo();

-- 3. MEDIUM: a guard/admin of building X could read a phone number from building Y
--    by passing X's id. Both people must be approved members of the SAME building.
create or replace function public.profile_phone_visible(p_viewee_id uuid, p_building_id uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
    if p_viewee_id = auth.uid() then return true; end if;
    if not exists (select 1 from public.building_members
                   where profile_id = p_viewee_id and building_id = p_building_id and status = 'approved') then
        return false;
    end if;
    if public.is_super_admin() then return true; end if;
    if not exists (select 1 from public.building_members
                   where profile_id = auth.uid() and building_id = p_building_id and status = 'approved') then
        return false;
    end if;
    return exists (select 1 from public.building_members
                   where profile_id = p_viewee_id and building_id = p_building_id and status = 'approved'
                     and role in ('admin', 'committee', 'guard'))
        or exists (select 1 from public.building_members
                   where profile_id = auth.uid() and building_id = p_building_id and status = 'approved'
                     and role in ('admin', 'committee', 'guard'))
        or coalesce((select share_phone from public.profiles where id = p_viewee_id), false);
end $$;

-- 4. MEDIUM: a vendor could list every resident's name. Vendors now see only the
--    office, guards, and people they already have a chat with.
create or replace function public.my_non_vendor_building_ids() returns setof uuid
language sql stable security definer set search_path = public as $$
    select building_id from public.building_members
    where profile_id = auth.uid() and status = 'approved' and role <> 'vendor';
$$;
revoke execute on function public.my_non_vendor_building_ids() from public, anon;
grant execute on function public.my_non_vendor_building_ids() to authenticated;

drop policy if exists building_members_select_peer on public.building_members;
create policy building_members_select_peer on public.building_members for select
    using (status = 'approved' and (
        building_id in (select public.my_non_vendor_building_ids())
        or (role in ('admin', 'committee', 'guard') and building_id in (select public.my_building_ids()))
    ));

create or replace function public.is_building_peer(p_other_profile_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
    select exists (
        select 1 from public.building_members me
        join public.building_members them on them.building_id = me.building_id
        where me.profile_id = auth.uid() and me.status = 'approved'
          and them.profile_id = p_other_profile_id and them.status = 'approved'
          and (me.role <> 'vendor' or them.role in ('admin', 'committee', 'guard')
               or exists (select 1 from public.conversations c
                          where (c.member_a = auth.uid() and c.member_b = p_other_profile_id)
                             or (c.member_b = auth.uid() and c.member_a = p_other_profile_id)))
    );
$$;

-- 5. MEDIUM: the log named the wrong admin (it used the old approved_by value), and
--    adding a member directly was not logged at all. Use the real logged-in user first.
create or replace function public.audit_building_members() returns trigger
language plpgsql security definer set search_path = public as $$
begin
    if tg_op = 'INSERT' then
        perform public.write_audit_log(new.building_id, coalesce(auth.uid(), new.approved_by),
            'member_added', 'building_members', new.id, null,
            jsonb_build_object('role', new.role, 'status', new.status));
    elsif new.role is distinct from old.role or new.status is distinct from old.status then
        perform public.write_audit_log(new.building_id, coalesce(auth.uid(), new.approved_by),
            'member_updated', 'building_members', new.id,
            jsonb_build_object('role', old.role, 'status', old.status),
            jsonb_build_object('role', new.role, 'status', new.status));
    end if;
    return new;
end $$;
drop trigger if exists audit_building_members_trigger on public.building_members;
create trigger audit_building_members_trigger after insert or update on public.building_members
    for each row execute function public.audit_building_members();

create or replace function public.audit_payments() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_building_id uuid;
begin
    if new.status is distinct from old.status then
        select building_id into v_building_id from public.bills where id = new.bill_id;
        perform public.write_audit_log(v_building_id, coalesce(auth.uid(), new.confirmed_by),
            'payment_' || new.status, 'payments', new.id,
            jsonb_build_object('status', old.status), jsonb_build_object('status', new.status));
    end if;
    return new;
end $$;

-- 6. HIGH for live: the cleanup job had QA's address written into it. Read this
--    project's own address and secret instead. Same job name = replaces the old job.
select cron.schedule('cleanup-visitor-photos-daily', '17 3 * * *', $job$
    select net.http_post(
        url := (select value from public.app_settings where key = 'supabase_url') || '/functions/v1/cleanup-visitor-photos',
        headers := jsonb_build_object('Content-Type', 'application/json', 'X-Trigger-Secret',
            (select decrypted_secret from vault.decrypted_secrets where name = 'send_push_trigger_secret')));
$job$);
