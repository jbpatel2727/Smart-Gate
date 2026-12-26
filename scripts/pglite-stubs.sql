-- Minimal stand-ins for the Supabase platform pieces PGlite doesn't ship
-- (auth/storage schemas, pg_net, Vault) -- just enough surface area for
-- every migration in supabase/migrations/ to apply cleanly and for
-- supabase/tests/security_rls.sql to run against the result. This file is
-- NOT applied to any real Supabase project -- it only exists for the local
-- PGlite replay in scripts/test-migration-replay.js.

create schema if not exists auth;
create schema if not exists storage;
create schema if not exists net;
create schema if not exists vault;
create schema if not exists extensions;

-- ---------- auth ----------
create table if not exists auth.users (
    id uuid primary key default gen_random_uuid(),
    phone text unique,
    email text unique,
    created_at timestamptz not null default now(),
    raw_app_meta_data jsonb not null default '{}'::jsonb,
    raw_user_meta_data jsonb not null default '{}'::jsonb
);

-- Real definition (confirmed against a live project): reads the same GUC
-- Supabase's PostgREST layer sets per-request. Tests drive this with
-- set_config('request.jwt.claims', ..., true), exactly like against a real
-- project, so every RLS policy and auth.uid() call in the real migrations
-- behaves identically here.
create or replace function auth.uid() returns uuid
language sql stable as $$
    select coalesce(
        current_setting('request.jwt.claim.sub', true),
        (current_setting('request.jwt.claims', true)::jsonb ->> 'sub')
    )::uuid
$$;

create or replace function auth.role() returns text
language sql stable as $$
    select coalesce(
        current_setting('request.jwt.claim.role', true),
        (current_setting('request.jwt.claims', true)::jsonb ->> 'role')
    )
$$;

-- ---------- storage ----------
-- Only what the storage RLS policies in 0006/0010/0012 reference.
create table if not exists storage.buckets (
    id text primary key,
    name text not null,
    public boolean not null default false
);
create table if not exists storage.objects (
    id uuid primary key default gen_random_uuid(),
    bucket_id text references storage.buckets(id),
    name text,
    owner uuid,
    created_at timestamptz not null default now()
);

-- Real Supabase Storage helper functions, reimplemented from their known
-- behavior (split on "/", foldername is everything but the last segment).
create or replace function storage.foldername(name text)
returns text[]
language plpgsql immutable as $$
declare
    _parts text[];
begin
    select string_to_array(name, '/') into _parts;
    return _parts[1:array_length(_parts, 1) - 1];
end
$$;

create or replace function storage.filename(name text)
returns text
language plpgsql immutable as $$
declare
    _parts text[];
begin
    select string_to_array(name, '/') into _parts;
    return _parts[array_length(_parts, 1)];
end
$$;

-- supabase_realtime: migrations ALTER this publication to add tables; the
-- publication just needs to exist for those statements to succeed.
do $$
begin
    if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
        create publication supabase_realtime;
    end if;
end $$;

-- ---------- net (pg_net stand-in) ----------
-- Real pg_net queues an async HTTP request and returns a request id; no
-- network stack exists inside PGlite's WASM sandbox, so this just no-ops
-- and returns a fake id. The triggers that call this (0039) are only being
-- tested here for "does the surrounding transaction still succeed", not for
-- actual delivery -- that part is already verified against the real
-- smartgate-qa-test project.
create or replace function net.http_post(url text, headers jsonb default '{}'::jsonb, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb, timeout_milliseconds int default 5000)
returns bigint
language sql as $$
    select 1::bigint
$$;

-- ---------- cron (pg_cron stand-in) ----------
-- pg_cron is a background-worker extension with no PGlite equivalent (PGlite
-- is a single-process WASM Postgres -- there's no worker process for a cron
-- job to run in). This just records the schedule so CREATE/REPLACE-style
-- migrations that call cron.schedule() apply cleanly; it never actually fires
-- a job -- that part is already verified against the real smartgate-qa-test
-- project (`select * from cron.job`/`cron.job_run_details`).
create schema if not exists cron;
create table if not exists cron.job (
    jobid bigint generated always as identity primary key,
    jobname text unique,
    schedule text,
    command text,
    active boolean not null default true
);
create or replace function cron.schedule(job_name text, schedule text, command text)
returns bigint language plpgsql as $$
declare v_id bigint;
begin
    insert into cron.job (jobname, schedule, command)
    values (job_name, schedule, command)
    on conflict (jobname) do update set schedule = excluded.schedule, command = excluded.command
    returning jobid into v_id;
    return v_id;
end;
$$;

-- ---------- vault (Supabase Vault stand-in) ----------
create table if not exists vault.secrets (
    id uuid primary key default gen_random_uuid(),
    name text unique,
    secret text not null,
    description text,
    created_at timestamptz not null default now()
);
create or replace view vault.decrypted_secrets as
    select id, name, secret as decrypted_secret, description, created_at from vault.secrets;
create or replace function vault.create_secret(p_secret text, p_name text default null, p_description text default null)
returns uuid
language plpgsql as $$
declare
    v_id uuid;
begin
    insert into vault.secrets (name, secret, description) values (p_name, p_secret, p_description) returning id into v_id;
    return v_id;
end;
$$;

-- Role stand-ins. PGlite's single connection runs as its own superuser, but
-- the real migrations GRANT/REVOKE against these specific role names, so
-- they need to exist for those statements to succeed.
do $$
begin
    if not exists (select 1 from pg_roles where rolname = 'anon') then
        create role anon;
    end if;
    if not exists (select 1 from pg_roles where rolname = 'authenticated') then
        create role authenticated;
    end if;
    if not exists (select 1 from pg_roles where rolname = 'service_role') then
        create role service_role;
    end if;
end $$;
