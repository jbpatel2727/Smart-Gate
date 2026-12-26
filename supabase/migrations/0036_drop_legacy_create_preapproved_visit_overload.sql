-- HIGH, reported directly by the user. The very first version of
-- create_preapproved_visit() (applied directly while 0024/0025 were being
-- iterated on, before the file in this repo was finalized) was missing the
-- p_id parameter -- 16 arguments, not 17. Once p_id was added, it was added
-- via a plain `create function` rather than `create or replace function`,
-- which in Postgres creates a SEPARATE overload (functions are identified by
-- name + argument types, not just name) rather than replacing the old one.
-- The 16-argument version was later dropped directly against the database,
-- outside of any migration file -- confirmed via this project's query logs,
-- which show the exact historical `create function` statements. This
-- migration formalizes that cleanup so the migration history is a complete,
-- trustworthy record of every change ever made to this database, and so a
-- fresh replay of this migration history can never reintroduce the stray
-- overload if anyone ever re-ran an older draft of 0024/0025 by hand again.
--
-- Verified: pg_proc currently shows exactly one overload (17 arguments,
-- matching 0024/0035) and no function in public has more than one overload
-- of any name.
drop function if exists public.create_preapproved_visit(
    uuid, uuid, uuid, text, text, text, text, int, text, text, text, text, text, text, uuid, uuid
);
