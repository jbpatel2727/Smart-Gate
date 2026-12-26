# 0041 — not needed, number skipped

`0041_reconcile_with_qa.sql` was going to repair gaps in `smartgate-qa-test`'s
RECORDED migration history (the `supabase_migrations.schema_migrations`
bookkeeping table), not its actual schema content.

Confirmed by `scripts/test-migration-replay.mjs`: replaying every migration
FILE in this repo (0001–0043, skipping this number) against a from-scratch
PGlite database produces a schema that matches `smartgate-qa-test`'s real
catalog object-for-object (tables, columns, constraints, indexes, functions,
grants, policies, triggers — 6,215 objects), with one pre-accepted,
comment-only exception documented in `TEST-REPORT.md` §4a.

Since the repo's own file history already reconciles cleanly without it,
0041 is intentionally left unused rather than filled with a no-op migration
just to avoid a gap in the numbering. This file exists only so the gap reads
as deliberate, not missing.
