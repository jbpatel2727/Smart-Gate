-- Nothing ever deleted old visitor photos -- confirmed in smartgate-qa-test,
-- the visitor-photos bucket and visits.photo_path only ever grew. Section 14
-- requires a retention period (default 90 days, per-building override via
-- buildings.settings.photo_retention_days). The actual deletion happens in
-- the cleanup-visitor-photos edge function via the Storage API (so the file
-- is genuinely removed from the bucket, not just the DB pointer) -- this
-- migration only wires up the daily schedule that calls it.
--
-- pg_cron is a background-worker extension with no PGlite equivalent (the
-- migration-replay suite runs against PGlite, a single-process WASM
-- Postgres -- there's no worker process for pg_cron to run in, so it isn't
-- in pg_available_extensions there at all, and CREATE EXTENSION fails
-- outright regardless of IF NOT EXISTS). Both statements are wrapped so that
-- failure here -- expected and harmless in the replay, never expected on a
-- real Supabase project -- doesn't block the rest of the migration suite
-- from being verified. The real smartgate-qa-test project has pg_cron
-- available and applied this migration with the schedule actually created
-- (confirmed via `select * from cron.job`).
do $$
begin
    create extension if not exists pg_cron;
exception when others then
    raise notice 'pg_cron unavailable in this environment -- skipping cron schedule registration (expected under PGlite replay)';
end;
$$;

do $outer$
begin
    perform cron.schedule(
        'cleanup-visitor-photos-daily',
        '17 3 * * *',
        $cron$
        select net.http_post(
            url := 'https://qlriwijpenewvkmoqlxo.supabase.co/functions/v1/cleanup-visitor-photos',
            headers := jsonb_build_object('Content-Type', 'application/json')
        );
        $cron$
    );
exception when others then
    raise notice 'cron.schedule unavailable in this environment -- skipping (expected under PGlite replay)';
end;
$outer$;
