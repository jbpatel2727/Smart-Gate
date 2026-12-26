-- HIGH, reported directly by the user. approve_visit_by_phone() (0034) left
-- notifying the unit to the CALLER -- guard-entry.html called notify() itself
-- after the RPC succeeded. notify() is a plain client-side fetch to the
-- send-push Edge Function; if the guard's browser crashes, loses network, or
-- is simply closed in the half-second between the RPC returning and that
-- fetch completing, the unit is never notified at all, with nothing in the
-- database ever retrying it. Confirmed: no trigger of any kind existed on
-- visit_approvals before this migration.
--
-- Fix: an AFTER INSERT trigger on visit_approvals, firing only for
-- method='phone' rows, that queues the same push notification directly from
-- Postgres via pg_net -- durably, the moment the row commits, regardless of
-- what the guard's browser does next. pg_net queues the HTTP call for a
-- background worker to deliver; it does not block or depend on the client
-- connection that triggered it. Wrapped in its own exception handler so a
-- notification failure (e.g. push not configured yet) can never roll back
-- the approval itself -- the same "best-effort, never blocks the gate
-- workflow" principle notify() already used client-side.
--
-- The project URL and anon key are read from a small server-only settings
-- table rather than hardcoded here, since this migration is shared between
-- smartgate-qa-test and the live project and the two have different values.
-- `alter database ... set app.settings.x` was the first approach tried, but
-- Supabase's hosted Postgres role does not grant permission to set custom
-- GUCs that way. RLS is enabled with zero policies, so PostgREST/the API can
-- never read or write this table at all -- only SECURITY DEFINER functions
-- (which bypass RLS) can. Each project populates its own two rows once,
-- outside of version control, the same way secrets/environment values
-- normally are.
create extension if not exists pg_net;

create table if not exists public.app_settings (
    key text primary key,
    value text not null
);
alter table public.app_settings enable row level security;

create function public.notify_unit_on_phone_approval()
returns trigger
language plpgsql
security definer set search_path = public
as $$
declare
    v_unit_id uuid;
    v_project_url text;
    v_anon_key text;
begin
    if new.method is distinct from 'phone' then
        return new;
    end if;

    begin
        select v.unit_id into v_unit_id from public.visits v where v.id = new.visit_id;
        select value into v_project_url from public.app_settings where key = 'supabase_url';
        select value into v_anon_key from public.app_settings where key = 'supabase_anon_key';

        if v_unit_id is not null and v_project_url is not null and v_anon_key is not null then
            perform net.http_post(
                url := v_project_url || '/functions/v1/send-push',
                headers := jsonb_build_object(
                    'Content-Type', 'application/json',
                    'Authorization', 'Bearer ' || v_anon_key,
                    'apikey', v_anon_key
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
        -- Never let a notification failure block the approval it's attached to.
        null;
    end;

    return new;
end;
$$;

create trigger trg_notify_unit_on_phone_approval
    after insert on public.visit_approvals
    for each row execute function public.notify_unit_on_phone_approval();
