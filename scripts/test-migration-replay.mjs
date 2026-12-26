// Permanent test: replays every migration in supabase/migrations/, in order,
// against a fresh in-memory Postgres (PGlite — real Postgres compiled to
// WASM, no Docker needed), then:
//   1. Confirms every migration applies with no error.
//   2. Seeds the same 7 sample users the real seed-test-fixtures Edge
//      Function creates on smartgate-qa-test, so...
//   3. ...supabase/tests/security_rls.sql can run against the replay
//      unmodified, exactly as it runs against the real QA project.
//   4. Compares the replay's catalog (tables, columns, constraints, indexes,
//      functions, grants, policies, triggers) against a frozen baseline
//      (scripts/qa-baseline.json) captured from smartgate-qa-test, and
//      reports any difference.
//
// Supabase platform pieces PGlite doesn't ship (auth/storage schemas,
// pg_net, Vault) are stubbed in scripts/pglite-stubs.sql — just enough
// surface area for the real migrations to apply and run unmodified.
//
// Run with: npm run test:migration-replay
// Rebaseline (after a deliberate, reviewed QA schema change) with:
//   npm run test:migration-replay -- --write-baseline
import { PGlite } from "@electric-sql/pglite";
import { pgcrypto } from "@electric-sql/pglite/contrib/pgcrypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, "..");
const migrationsDir = path.join(repoRoot, "supabase", "migrations");
const baselinePath = path.join(__dirname, "qa-baseline.json");
const writeBaseline = process.argv.includes("--write-baseline");
const liveOrder = process.argv.includes("--live-order");

function fail(msg) {
    console.error(`\nFAIL: ${msg}`);
    process.exit(1);
}

// create extension if not exists pg_net / supabase_vault: neither is a real
// loadable extension inside PGlite's WASM sandbox. The stub already creates
// equivalent `net`/`vault` schemas by hand, so these two specific statements
// are no-ops here — everything else in every migration file runs verbatim.
function stripUnsupportedExtensions(sql) {
    return sql
        .replace(/create extension if not exists pg_net;/gi, "-- (stubbed for PGlite replay: pg_net)")
        .replace(/create extension if not exists supabase_vault;/gi, "-- (stubbed for PGlite replay: supabase_vault)");
}

// Shared by npm run test:security (scripts/test-security.js), which needs
// exactly steps 1-3 below (build + seed + run security_rls.sql) and nothing
// about the QA baseline diff -- the whole point of routing it through here is
// that it then never needs a live DATABASE_URL/password at all. Returns the
// still-open db so a caller can inspect it further (or must call db.close()
// when done); does NOT write baselines or run the catalog diff -- that's this
// file's own run() below, for the migration-replay command specifically.
export async function buildReplayAndRunSecuritySuite({ liveOrder = false, log = console.log } = {}) {
    const db = new PGlite({ extensions: { pgcrypto } });

    log("Loading PGlite platform stubs (auth/storage/net/vault)...");
    await db.exec(fs.readFileSync(path.join(__dirname, "pglite-stubs.sql"), "utf-8"));

    await db.exec(`
        grant usage on schema public to anon, authenticated, service_role;
        grant usage on schema auth, storage, vault, net to anon, authenticated, service_role;
        alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
        alter default privileges in schema public grant usage, select on sequences to anon, authenticated, service_role;
        grant all on all tables in schema public to anon, authenticated, service_role;
    `);

    const allFiles = fs.readdirSync(migrationsDir)
        .filter((f) => f.endsWith(".sql"))
        .sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));

    let files = allFiles;
    if (liveOrder) {
        const coreFiles = allFiles.filter((f) => /^000[1-9]_|^001[0-4]_/.test(f));
        const liveOnlyFix = allFiles.filter((f) => f.startsWith("0032_"));
        const rest = allFiles.filter((f) => !coreFiles.includes(f) && !liveOnlyFix.includes(f));
        files = [...coreFiles, ...liveOnlyFix, ...rest];
    }

    log(`Replaying ${files.length} migrations in ${liveOrder ? "LIVE" : "repo"} order...`);
    for (const file of files) {
        const sql = stripUnsupportedExtensions(fs.readFileSync(path.join(migrationsDir, file), "utf-8"));
        try {
            await db.exec(sql);
        } catch (err) {
            await db.close();
            throw new Error(`migration ${file} did not apply cleanly:\n${err.message}`);
        }
    }
    log("All migrations applied without error.\n");

    log("Seeding the 7 sample users (mirrors seed-test-fixtures)...");
    await seedFixtures(db);
    log("Fixtures seeded.\n");

    log("Running supabase/tests/security_rls.sql against the replay...");
    const securitySql = fs.readFileSync(path.join(repoRoot, "supabase", "tests", "security_rls.sql"), "utf-8");
    try {
        await db.exec(securitySql);
        log("Security regression suite: PASSED.\n");
    } catch (err) {
        await db.close();
        throw new Error(`security_rls.sql failed against the PGlite replay:\n${err.message}`);
    }

    return db;
}

async function run() {
    let db;
    try {
        db = await buildReplayAndRunSecuritySuite({ liveOrder });
    } catch (err) {
        fail(err.message);
        return;
    }

    console.log("Capturing replay catalog (tables/columns/constraints/indexes/functions/grants/policies/triggers)...");
    const catalog = await captureCatalog(db);

    if (writeBaseline) {
        fs.writeFileSync(baselinePath, JSON.stringify(catalog, null, 2));
        console.log(`Baseline written to ${baselinePath}.`);
        await db.close();
        return;
    }

    if (!fs.existsSync(baselinePath)) {
        console.warn(`No baseline found at ${baselinePath} -- run with --write-baseline once (after capturing it from the real QA project) to create one. Skipping catalog comparison.`);
        await db.close();
        return;
    }

    const baseline = JSON.parse(fs.readFileSync(baselinePath, "utf-8"));
    const diffs = diffCatalogs(baseline, catalog);
    await db.close();

    if (diffs.length > 0) {
        console.error(`\nFAIL: ${diffs.length} difference(s) between the replay and the QA baseline:`);
        for (const d of diffs) console.error(`  - ${d}`);
        process.exit(1);
    }

    console.log(`\nPASSED: replay matches the QA baseline on all ${Object.values(catalog).reduce((n, v) => n + v.length, 0)} objects.`);
}

async function seedFixtures(db) {
    const DEMO_RESIDENCY = "00000000-0000-0000-0000-000000000001";
    const users = [
        { phone: "919999900000", name: "Super Admin", superAdmin: true },
        { phone: "919999900001", name: "Admin Patel" },
        { phone: "919999900002", name: "Owner Shah" },
        { phone: "919999900003", name: "Tenant Mehta" },
        { phone: "919999900004", name: "Guard Singh" },
        { phone: "919999900005", name: "Vendor Kumar" },
        { phone: "919999900006", name: "Reception Desai" }
    ];

    await db.query(`update public.buildings set name = 'Demo Residency', join_code = 'DEMO1234' where id = $1`, [DEMO_RESIDENCY]);

    let hub = await db.query(`select id from public.buildings where join_code = 'HUB12345'`);
    let hubId;
    if (hub.rows.length > 0) {
        hubId = hub.rows[0].id;
    } else {
        const created = await db.query(
            `insert into public.buildings (name, type, address, join_code) values ('Demo Business Hub', 'commercial', 'MG Road, Ahmedabad', 'HUB12345') returning id`
        );
        hubId = created.rows[0].id;
        const block = await db.query(
            `insert into public.blocks (building_id, name, kind, sort_order) values ($1, 'Tower 1', 'tower', 1) returning id`, [hubId]
        );
        await db.query(
            `insert into public.units (building_id, block_id, floor, number, kind, label) values
                ($1, $2, '1', 'G-01', 'shop', 'Shop G-01'), ($1, $2, '2', '201', 'office', 'Office 201')`,
            [hubId, block.rows[0].id]
        );
    }

    const unitA101 = await db.query(`select id from public.units where building_id = $1 and label = 'A-101'`, [DEMO_RESIDENCY]);
    const unitB201 = await db.query(`select id from public.units where building_id = $1 and label = 'B-201'`, [DEMO_RESIDENCY]);

    const profileIds = {};
    for (const u of users) {
        const existing = await db.query(`select id from public.profiles where phone = $1`, [u.phone]);
        if (existing.rows.length > 0) {
            profileIds[u.phone] = existing.rows[0].id;
            continue;
        }
        const created = await db.query(
            `insert into auth.users (phone, raw_user_meta_data) values ($1, jsonb_build_object('full_name', $2::text)) returning id`,
            [u.phone, u.name]
        );
        profileIds[u.phone] = created.rows[0].id;
        // handle_new_user() (0001) creates the profiles row from auth.users;
        // re-fetch full_name/phone onto it the same way a real sign-in would.
        await db.query(
            `insert into public.profiles (id, phone, full_name, is_super_admin) values ($1, $2, $3, $4)
             on conflict (id) do update set full_name = excluded.full_name, is_super_admin = excluded.is_super_admin`,
            [created.rows[0].id, u.phone, u.name, !!u.superAdmin]
        );
    }

    async function approve(phone, buildingId, role) {
        await db.query(
            `insert into public.building_members (building_id, profile_id, role, status, approved_at) values ($1, $2, $3, 'approved', now())
             on conflict (building_id, profile_id, role) do update set status = 'approved'`,
            [buildingId, profileIds[phone], role]
        );
    }
    await approve("919999900001", DEMO_RESIDENCY, "admin");
    await approve("919999900002", DEMO_RESIDENCY, "landlord");
    await approve("919999900003", DEMO_RESIDENCY, "tenant");
    await approve("919999900004", DEMO_RESIDENCY, "guard");
    await approve("919999900005", DEMO_RESIDENCY, "vendor");
    await approve("919999900006", hubId, "staff");

    if (unitA101.rows.length > 0) {
        await db.query(
            `insert into public.unit_members (unit_id, profile_id, relation, is_primary) values ($1, $2, 'owner', true)
             on conflict (unit_id, profile_id) do nothing`,
            [unitA101.rows[0].id, profileIds["919999900002"]]
        );
    }
    if (unitB201.rows.length > 0) {
        await db.query(
            `insert into public.unit_members (unit_id, profile_id, relation, is_primary) values ($1, $2, 'tenant', true)
             on conflict (unit_id, profile_id) do nothing`,
            [unitB201.rows[0].id, profileIds["919999900003"]]
        );
    }

    await db.query(
        `insert into public.vendors (building_id, name, phone, categories, profile_id, active)
         values ($1, 'Vendor Kumar', '+919999900005', array['Plumber','Electrician'], $2, true)
         on conflict do nothing`,
        [DEMO_RESIDENCY, profileIds["919999900005"]]
    );
}

async function captureCatalog(db) {
    const q = async (sql) => (await db.query(sql)).rows;
    return {
        tables: await q(`select table_name from information_schema.tables where table_schema='public' order by 1`),
        columns: await q(`select table_name, column_name, data_type, is_nullable, column_default from information_schema.columns where table_schema='public' order by 1,2`),
        // Auto-generated "<table>_<column>_not_null" CHECK constraints are how
        // newer Postgres surfaces plain NOT NULL columns in this view -- not a
        // real constraint anyone authored, and PGlite's bundled Postgres
        // version doesn't always represent them identically to Supabase's.
        // Nullability itself is still fully covered by the "columns" capture.
        constraints: await q(`select table_name, constraint_name, constraint_type from information_schema.table_constraints where table_schema='public' and not (constraint_type='CHECK' and constraint_name like '%\\_not\\_null') order by 1,2`),
        indexes: await q(`select tablename, indexname, indexdef from pg_indexes where schemaname='public' order by 1,2`),
        functions: await q(`select p.proname, pg_get_function_identity_arguments(p.oid) as args, pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and not exists (select 1 from pg_depend d where d.objid=p.oid and d.deptype='e') order by 1,2`),
        grants: await q(`select table_name, grantee, privilege_type, column_name from (
            select table_name, grantee, privilege_type, null::text as column_name from information_schema.table_privileges where table_schema='public' and grantee in ('anon','authenticated','service_role')
            union all
            select table_name, grantee, privilege_type, column_name from information_schema.column_privileges where table_schema='public' and grantee in ('anon','authenticated','service_role')
        ) x order by 1,2,3,4`),
        policies: await q(`select tablename, policyname, cmd, qual, with_check from pg_policies where schemaname='public' order by 1,2`),
        triggers: await q(`select c.relname as table_name, t.tgname, pg_get_triggerdef(t.oid) as def from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and not t.tgisinternal order by 1,2`)
    };
}

// Known, explicitly accepted exceptions -- confirmed cosmetic-only (comment
// text inside a function body, zero behavioral difference), found
// independently by both the user's own PGlite-based check and this harness.
// QA's live request_join_by_code() predates a later repo-only comment
// improvement and was never re-applied there; not worth a no-op migration
// just to re-push a comment. Add future accepted exceptions here with the
// same reasoning, not silently.
const ACCEPTED_DIFFS = [
    /^functions: in (QA baseline but missing from replay|replay but not in QA baseline): \{"proname":"request_join_by_code".*$/
];

function diffCatalogs(baseline, current) {
    const diffs = [];
    for (const key of Object.keys(baseline)) {
        const a = JSON.stringify(baseline[key]);
        const b = JSON.stringify(current[key] ?? []);
        if (a !== b) {
            const aSet = new Set(baseline[key].map((r) => JSON.stringify(r)));
            const bSet = new Set((current[key] ?? []).map((r) => JSON.stringify(r)));
            const missing = [...aSet].filter((r) => !bSet.has(r));
            const extra = [...bSet].filter((r) => !aSet.has(r));
            for (const m of missing) diffs.push(`${key}: in QA baseline but missing from replay: ${m}`);
            for (const e of extra) diffs.push(`${key}: in replay but not in QA baseline: ${e}`);
        }
    }
    return diffs.filter((d) => !ACCEPTED_DIFFS.some((re) => re.test(d)));
}

// Only auto-run when executed directly (`node scripts/test-migration-replay.mjs`)
// -- scripts/test-security.mjs imports buildReplayAndRunSecuritySuite from this
// same file, and ES module top-level code runs on import too, so without this
// guard importing it would ALSO kick off this file's own full run() (replay +
// catalog diff), duplicating the entire replay a second time for no reason.
if (import.meta.url === pathToFileURL(process.argv[1]).href) {
    run().catch((err) => fail(err.stack || err.message));
}
