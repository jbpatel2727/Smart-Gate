// Permanent HTTP-level test for the send-push Edge Function -- things
// supabase/tests/security_rls.sql structurally cannot cover, since that
// suite runs inside a single rolled-back Postgres transaction and this
// function is reached over real HTTP (CORS, auth headers, the live deployed
// code), not a plain SQL call.
//
// Covers, in order:
//   1. CORS preflight (OPTIONS) returns 204 with Access-Control-Allow-*
//      headers -- it used to return 500 with no CORS headers at all,
//      which a real browser reports as an opaque network failure.
//   2. No credentials at all -> 401.
//   3. The anon/publishable key alone (no real user JWT) -> 401 -- this used
//      to be enough on its own to notify any unit/building/profile.
//   4/5. Trigger-secret-authenticated calls with more than one, or zero,
//      target types -> 400 (a request could previously pass authorization
//      on one target type while still notifying an unauthorized second one).
//   6. Trigger-secret-authenticated call with a real unit_id -> 200 with a
//      correct recipient count -- proves the unit_members/building_members
//      two-query fix actually resolves recipients (the old embed syntax
//      required a foreign key that doesn't exist and would throw).
//
// Needs SUPABASE_URL, SUPABASE_ANON_KEY, and (for tests 4-6 only, which
// exercise the trusted server path) SEND_PUSH_TRIGGER_SECRET as environment
// variables. The trigger secret lives only in that project's Supabase Vault
// (per-project, random, created by migration 0043) -- never hardcoded here.
// Tests 4-6 are skipped with a clear message if it isn't provided, rather
// than failing or embedding a real secret in the repo.
//
// Run with: SUPABASE_URL=... SUPABASE_ANON_KEY=... SEND_PUSH_TRIGGER_SECRET=... node scripts/test-send-push.mjs
// (SEND_PUSH_TRIGGER_SECRET optional; CORS/no-key/anon-key tests still run without it)

const SUPABASE_URL = process.env.SUPABASE_URL;
const ANON_KEY = process.env.SUPABASE_ANON_KEY;
const TRIGGER_SECRET = process.env.SEND_PUSH_TRIGGER_SECRET;
const TEST_UNIT_ID = process.env.SEND_PUSH_TEST_UNIT_ID; // a real units.id with >=1 approved member, for test 6

if (!SUPABASE_URL || !ANON_KEY) {
    console.error("FAIL: SUPABASE_URL and SUPABASE_ANON_KEY environment variables are required.");
    process.exit(1);
}

const FN_URL = `${SUPABASE_URL.replace(/\/$/, "")}/functions/v1/send-push`;
let failures = 0;

function assert(cond, msg) {
    if (!cond) {
        console.error(`FAIL: ${msg}`);
        failures++;
    } else {
        console.log(`pass: ${msg}`);
    }
}

async function main() {
    // ---------- 1. CORS preflight ----------
    const preflight = await fetch(FN_URL, { method: "OPTIONS" });
    assert(preflight.status === 204, `OPTIONS preflight returns 204 (got ${preflight.status})`);
    assert(!!preflight.headers.get("access-control-allow-origin"), "OPTIONS response includes Access-Control-Allow-Origin");
    assert(!!preflight.headers.get("access-control-allow-headers"), "OPTIONS response includes Access-Control-Allow-Headers");

    // ---------- 2. No credentials ----------
    const noKey = await fetch(FN_URL, {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ event_type: "sos_alert", record_id: "00000000-0000-0000-0000-000000000000" })
    });
    assert(noKey.status === 401, `No credentials at all is rejected with 401 (got ${noKey.status})`);

    // ---------- 3. Anon key alone ----------
    const anonOnly = await fetch(FN_URL, {
        method: "POST", headers: { "Content-Type": "application/json", apikey: ANON_KEY },
        body: JSON.stringify({ event_type: "sos_alert", record_id: "00000000-0000-0000-0000-000000000000" })
    });
    assert(anonOnly.status === 401, `The anon/publishable key alone is rejected with 401 (got ${anonOnly.status})`);

    if (!TRIGGER_SECRET) {
        console.warn("\nSkipping tests 4-6 (need SEND_PUSH_TRIGGER_SECRET from this project's Supabase Vault).");
        finish();
        return;
    }

    // ---------- 4/5. exactly-one-target-type ----------
    const twoTargets = await fetch(FN_URL, {
        method: "POST", headers: { "Content-Type": "application/json", apikey: ANON_KEY, "x-trigger-secret": TRIGGER_SECRET },
        body: JSON.stringify({ target: { unit_id: "00000000-0000-0000-0000-000000000000", profile_ids: ["00000000-0000-0000-0000-000000000001"] }, title: "t", body: "b" })
    });
    assert(twoTargets.status === 400, `Two target types in one request is rejected with 400 (got ${twoTargets.status})`);

    const zeroTargets = await fetch(FN_URL, {
        method: "POST", headers: { "Content-Type": "application/json", apikey: ANON_KEY, "x-trigger-secret": TRIGGER_SECRET },
        body: JSON.stringify({ target: {}, title: "t", body: "b" })
    });
    assert(zeroTargets.status === 400, `Zero target types is rejected with 400 (got ${zeroTargets.status})`);

    if (!TEST_UNIT_ID) {
        console.warn("\nSkipping test 6 (need SEND_PUSH_TEST_UNIT_ID -- a real units.id with >=1 approved member).");
        finish();
        return;
    }

    // ---------- 6. unit_id recipient resolution (the former embed/FK bug) ----------
    const unitCall = await fetch(FN_URL, {
        method: "POST", headers: { "Content-Type": "application/json", apikey: ANON_KEY, "x-trigger-secret": TRIGGER_SECRET },
        body: JSON.stringify({ target: { unit_id: TEST_UNIT_ID }, title: "Test", body: "Test" })
    });
    const unitBody = await unitCall.json();
    assert(unitCall.status === 200, `unit_id target resolves without the old embed/FK error (got ${unitCall.status}: ${JSON.stringify(unitBody)})`);
    assert(typeof unitBody.recipients === "number" && unitBody.recipients >= 1, `unit_id target reports a recipient count >= 1 (got ${unitBody.recipients})`);

    finish();
}

function finish() {
    if (failures > 0) {
        console.error(`\n${failures} test(s) failed.`);
        process.exit(1);
    }
    console.log("\nAll send-push HTTP tests passed.");
}

main().catch((err) => {
    console.error("FAIL:", err);
    process.exit(1);
});
