// Daily retention job for visitor photos (section 14). Runs on a schedule via
// pg_cron -> pg_net -> this function (see migrations 0054/0058), never ad hoc
// from the client.
//
// Caller check mirrors send-push's trigger-secret path exactly: the cron job
// (0058) sends X-Trigger-Secret built from the same Vault secret
// (send_push_trigger_secret), checked here via the same get_vault_secret()
// RPC. Unlike send-push, there is no second "real user JWT" path -- nothing
// in the app ever has a legitimate reason to call this directly, so a
// mismatched/missing secret is always a 401, full stop.
//
// Deletes through the Storage API (supabase.storage.from(...).remove()), not
// raw SQL -- removing a row from storage.objects does not free the
// underlying object in the S3-compatible backend, so an SQL-only "cleanup"
// would silently leave the actual file in place while looking like it
// worked. photo_path is cleared only once remove() returns with no error --
// the Storage bulk-delete API only reports entries it actually deleted in
// THIS call, so a path that was already gone (e.g. a retried run after a
// previous partial failure) legitimately comes back absent from `removed`
// even though the postcondition ("file is not in the bucket") already holds.
// Gating on "no error" rather than "name appears in removed" is what makes
// the job self-healing instead of permanently stuck on an already-deleted file.
//
// Retention period is per-building: buildings.settings->>'photo_retention_days',
// validated as a whole number from 7 to 365 -- anything else (missing,
// fractional, negative, zero, over a year) falls back to 90 rather than
// silently keeping photos forever or deleting same-day photos.
//
// Processes in batches of 100 visits per Storage API call. Any failed query
// or failed batch delete makes the whole response an error (500) -- a
// partial silent success here would look identical to "nothing needed
// cleaning" from the caller's side, which is exactly the failure mode this
// job exists to avoid for the photos themselves.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const DEFAULT_RETENTION_DAYS = 90;
const MIN_RETENTION_DAYS = 7;
const MAX_RETENTION_DAYS = 365;
const BATCH_SIZE = 100;

function resolveRetentionDays(raw: unknown): number {
    const n = Number(raw);
    if (Number.isInteger(n) && n >= MIN_RETENTION_DAYS && n <= MAX_RETENTION_DAYS) return n;
    return DEFAULT_RETENTION_DAYS;
}

function chunk<T>(arr: T[], size: number): T[][] {
    const out: T[][] = [];
    for (let i = 0; i < arr.length; i += size) out.push(arr.slice(i, i + size));
    return out;
}

async function q<T>(promise: PromiseLike<{ data: T; error: { message: string } | null }>): Promise<T> {
    const { data, error } = await promise;
    if (error) {
        console.error("cleanup-visitor-photos query failed:", error.message);
        throw new Error(error.message);
    }
    return data;
}

Deno.serve(async (req) => {
    try {
        const supabaseAdmin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

        const expectedTriggerSecret = await q(
            supabaseAdmin.rpc("get_vault_secret", { p_name: "send_push_trigger_secret" })
        ) as unknown as string | null;
        const providedTriggerSecret = req.headers.get("x-trigger-secret");
        const authorized = !!expectedTriggerSecret && !!providedTriggerSecret && providedTriggerSecret === expectedTriggerSecret;
        if (!authorized) {
            return new Response(JSON.stringify({ error: "Unauthorized" }), { status: 401, headers: { "Content-Type": "application/json" } });
        }

        const buildings = await q(supabaseAdmin.from("buildings").select("id, settings"));

        let totalDeleted = 0;
        let totalFailed = 0;
        let hadError = false;
        const perBuilding: Record<string, { deleted: number; failed: number; error?: string }> = {};

        for (const building of buildings as { id: string; settings: Record<string, unknown> }[]) {
            const retentionDays = resolveRetentionDays(building.settings?.photo_retention_days);
            const cutoff = new Date(Date.now() - retentionDays * 24 * 60 * 60 * 1000).toISOString();

            let visits: { id: string; photo_path: string }[];
            try {
                visits = await q(
                    supabaseAdmin.from("visits").select("id, photo_path")
                        .eq("building_id", building.id)
                        .not("photo_path", "is", null)
                        .lt("created_at", cutoff)
                );
            } catch (err) {
                hadError = true;
                perBuilding[building.id] = { deleted: 0, failed: 0, error: String(err) };
                continue;
            }

            if (visits.length === 0) continue;

            let buildingDeleted = 0;
            let buildingFailed = 0;
            let buildingError: string | undefined;

            for (const batch of chunk(visits, BATCH_SIZE)) {
                const paths = batch.map((v) => v.photo_path);
                const { error: removeErr } = await supabaseAdmin.storage.from("visitor-photos").remove(paths);

                if (removeErr) {
                    hadError = true;
                    buildingFailed += batch.length;
                    buildingError = removeErr.message;
                    continue;
                }

                const ids = batch.map((v) => v.id);
                const { error: updateErr } = await supabaseAdmin.from("visits").update({ photo_path: null }).in("id", ids);

                if (updateErr) {
                    hadError = true;
                    buildingFailed += batch.length;
                    buildingError = updateErr.message;
                    continue;
                }

                buildingDeleted += batch.length;
            }

            totalDeleted += buildingDeleted;
            totalFailed += buildingFailed;
            perBuilding[building.id] = buildingError
                ? { deleted: buildingDeleted, failed: buildingFailed, error: buildingError }
                : { deleted: buildingDeleted, failed: buildingFailed };
        }

        return new Response(JSON.stringify({ totalDeleted, totalFailed, perBuilding }), {
            status: hadError ? 500 : 200,
            headers: { "Content-Type": "application/json" }
        });
    } catch (err) {
        console.error("cleanup-visitor-photos error:", err);
        return new Response(JSON.stringify({ error: String(err) }), { status: 500, headers: { "Content-Type": "application/json" } });
    }
});
