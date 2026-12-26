-- HIGH + follow-up, reported directly by the user.
--
-- HIGH: send-push ran with verify_jwt off and did no caller check at all --
-- the publishable/anon key alone was enough to make it notify any unit,
-- building, or profile_ids the caller named, with zero authorization. Fixed
-- in supabase/functions/send-push/index.ts: a database trigger call (0039)
-- now authenticates with a shared secret kept in Supabase Vault, sent as
-- X-Trigger-Secret; every other caller must present a real user JWT, which
-- is verified and checked against the specific target requested (approved
-- member of the unit's building / the building itself, or sharing a
-- building with every profile_ids target). Recipient resolution for the
-- unit_id target now also requires status='approved' (building_admins_of/
-- building_roles_of already did).
--
-- Follow-up: app_settings is empty on a clean install, which made
-- notify_unit_on_phone_approval() silently do nothing -- no error, no log,
-- just a push that never happened. Fixed with an explicit
-- check_app_settings() an operator can run after setup to get a clear
-- exception naming exactly what's missing, and the trigger itself now
-- RAISE WARNINGs (visible in logs, never blocks the approval) instead of
-- silently swallowing a missing value.
--
-- PER-PROJECT SETUP STEP (not in this migration -- see why below):
--   1. insert into public.app_settings (key, value) values
--        ('supabase_url', '<THIS project''s own URL>'),
--        ('supabase_anon_key', '<THIS project''s own anon/publishable key>')
--      on conflict (key) do update set value = excluded.value;
--      Live must use live's own URL/key -- never copy QA's values.
--   2. The vault secret below is created automatically by this migration,
--      with a random value generated per project at apply time -- nothing
--      to copy between environments, and it is never written to a
--      migration file or the repo in plaintext.
--   3. select public.check_app_settings(); -- must return with no exception.

create extension if not exists supabase_vault;

-- Idempotent: only creates the secret if this project doesn't already have
-- one by this name, so re-running this migration never overwrites it.
do $$
begin
    if not exists (select 1 from vault.secrets where name = 'send_push_trigger_secret') then
        perform vault.create_secret(
            encode(gen_random_bytes(32), 'hex'),
            'send_push_trigger_secret',
            'Shared secret: only the visit_approvals phone-notify trigger and send-push know this value.'
        );
    end if;
end $$;

-- vault.decrypted_secrets is not exposed via PostgREST directly, and
-- decrypting it needs privilege ordinary roles don't have -- this wrapper is
-- the only way the send-push Edge Function (calling over the API, via its
-- service-role client) can ever read the secret back out.
create or replace function public.get_vault_secret(p_name text)
returns text
language sql
security definer set search_path = public, vault
as $$
    select decrypted_secret from vault.decrypted_secrets where name = p_name;
$$;
revoke execute on function public.get_vault_secret(text) from public, anon, authenticated;
grant execute on function public.get_vault_secret(text) to service_role;

create or replace function public.check_app_settings()
returns void
language plpgsql
security definer set search_path = public, vault
as $$
declare
    v_missing text[] := array[]::text[];
begin
    if not exists (select 1 from public.app_settings where key = 'supabase_url' and value is not null and value <> '') then
        v_missing := v_missing || 'app_settings.supabase_url';
    end if;
    if not exists (select 1 from public.app_settings where key = 'supabase_anon_key' and value is not null and value <> '') then
        v_missing := v_missing || 'app_settings.supabase_anon_key';
    end if;
    if not exists (
        select 1 from vault.decrypted_secrets
        where name = 'send_push_trigger_secret' and decrypted_secret is not null and decrypted_secret <> ''
    ) then
        v_missing := v_missing || 'vault secret "send_push_trigger_secret"';
    end if;

    if array_length(v_missing, 1) > 0 then
        raise exception 'Per-project setup incomplete, missing: %. See the live deployment plan''s per-project setup step.', array_to_string(v_missing, ', ');
    end if;
end;
$$;
revoke execute on function public.check_app_settings() from public, anon, authenticated;
grant execute on function public.check_app_settings() to service_role;

create or replace function public.notify_unit_on_phone_approval()
returns trigger
language plpgsql
security definer set search_path = public, vault
as $$
declare
    v_unit_id uuid;
    v_project_url text;
    v_anon_key text;
    v_trigger_secret text;
begin
    if new.method is distinct from 'phone' then
        return new;
    end if;

    begin
        select v.unit_id into v_unit_id from public.visits v where v.id = new.visit_id;
        select value into v_project_url from public.app_settings where key = 'supabase_url';
        select value into v_anon_key from public.app_settings where key = 'supabase_anon_key';
        select decrypted_secret into v_trigger_secret from vault.decrypted_secrets where name = 'send_push_trigger_secret';

        if v_unit_id is null or v_project_url is null or v_anon_key is null or v_trigger_secret is null then
            raise warning 'notify_unit_on_phone_approval: per-project setup incomplete (missing unit/app_settings/vault secret) -- notification skipped for visit_approvals row on visit %', new.visit_id;
        else
            perform net.http_post(
                url := v_project_url || '/functions/v1/send-push',
                headers := jsonb_build_object(
                    'Content-Type', 'application/json',
                    'Authorization', 'Bearer ' || v_anon_key,
                    'apikey', v_anon_key,
                    'X-Trigger-Secret', v_trigger_secret
                ),
                body := jsonb_build_object(
                    'target', jsonb_build_object('unit_id', v_unit_id),
                    'title', 'Visitor decision recorded by guard',
                    'body', format(
                        '%s''s phone decision (%s) for your visitor was recorded by the guard at the gate.',
                        coalesce(new.approver_name, 'A resident'), new.decision
                    ),
                    'data', jsonb_build_object('link', '/visitor.html')
                )
            );
        end if;
    exception when others then
        raise warning 'notify_unit_on_phone_approval failed for visit % : %', new.visit_id, sqlerrm;
    end;

    return new;
end;
$$;
