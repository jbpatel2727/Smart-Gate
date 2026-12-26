// Runs supabase/tests/security_rls.sql against a from-scratch PGlite replay of
// every migration (same mechanism as scripts/test-migration-replay.mjs) --
// never against a live database connection, so this needs no DATABASE_URL and
// no project password. The .sql file wraps everything in its own
// begin/rollback, so a passing run never touches anything outside the
// in-memory replay instance to begin with.
import { buildReplayAndRunSecuritySuite } from "./test-migration-replay.mjs";

(async () => {
    try {
        const db = await buildReplayAndRunSecuritySuite();
        await db.close();
        console.log("PASS: all security/RLS assertions passed (PGlite replay).");
        process.exitCode = 0;
    } catch (err) {
        console.error("FAIL:", err.message);
        process.exitCode = 1;
    }
})();
