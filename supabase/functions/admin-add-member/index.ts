// New feature (QA-driven): section 4 of the master test plan assumes "admin adds
// a person by mobile number" exists. It didn't — admin.html could only
// approve/reject a request that already existed, and a building_members row
// could previously only be created by direct SQL or the person's own
// self-request. This is the missing piece.
//
// Runs server-side (service role) because creating a brand-new auth.users row
// for someone who has never signed in requires the Admin API — no client-side
// key can do that, by design. The calling admin's identity and building-admin
// rights are verified first with their own JWT before any privileged action
// runs.
//
// Request body: { building_id, phone, full_name?, role }
//
// CRITICAL, reported directly by the user: no CORS handling -- a real
// browser's preflight OPTIONS request used to hit req.json() with no body,
// throw, and come back as a 500 with no CORS headers at all, which the
// browser reports as a generic network failure, never reaching the actual
// handler. OPTIONS is now answered before any body is read, and every
// response (including every error path) carries the same CORS headers.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const CORS_HEADERS = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS"
};

function jsonResponse(obj: unknown, status = 200) {
    return new Response(JSON.stringify(obj), { status, headers: { "Content-Type": "application/json", ...CORS_HEADERS } });
}

const VALID_ROLES = ["admin", "committee", "guard", "vendor", "landlord", "tenant", "staff"];

function toE164(raw: string): string | null {
    let digits = String(raw).replace(/[^\d]/g, "");
    if (digits.length === 12 && digits.startsWith("91")) digits = digits.slice(2);
    if (digits.length === 11 && digits.startsWith("0")) digits = digits.slice(1);
    return digits.length === 10 ? `+91${digits}` : null;
}

Deno.serve(async (req) => {
    if (req.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: CORS_HEADERS });
    }
    try {
        const { building_id, phone, full_name, role } = await req.json();
        if (!building_id || !phone || !role) {
            return jsonResponse({ error: "building_id, phone, and role are required" }, 400);
        }
        if (!VALID_ROLES.includes(role)) {
            return jsonResponse({ error: `Invalid role. Must be one of: ${VALID_ROLES.join(", ")}` }, 400);
        }
        const e164 = toE164(phone);
        if (!e164) return jsonResponse({ error: "Enter a valid 10-digit mobile number." }, 400);

        const authHeader = req.headers.get("Authorization") ?? "";
        const supabaseUser = createClient(
            Deno.env.get("SUPABASE_URL")!,
            Deno.env.get("SUPABASE_ANON_KEY")!,
            { global: { headers: { Authorization: authHeader } } }
        );
        const { data: { user } } = await supabaseUser.auth.getUser();
        if (!user) return jsonResponse({ error: "Not authenticated" }, 401);

        const supabaseAdmin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

        // Mirrors is_building_admin(): super admin, or an approved admin/committee
        // member of THIS building. Checked server-side with the service-role
        // client since auth.uid() isn't set outside a real user session.
        const { data: callerProfile } = await supabaseAdmin
            .from("profiles").select("is_super_admin").eq("id", user.id).maybeSingle();
        let isAuthorized = !!callerProfile?.is_super_admin;
        if (!isAuthorized) {
            const { data: callerMembership } = await supabaseAdmin
                .from("building_members")
                .select("role")
                .eq("building_id", building_id)
                .eq("profile_id", user.id)
                .eq("status", "approved")
                .in("role", ["admin", "committee"])
                .maybeSingle();
            isAuthorized = !!callerMembership;
        }
        if (!isAuthorized) return jsonResponse({ error: "You are not an admin of this building." }, 403);

        // Find-or-create the target profile. A real sign-in later re-uses this
        // same auth.users row (matched by phone), it never creates a duplicate.
        //
        // profiles.phone mirrors auth.users.phone, which Supabase Auth always
        // stores WITHOUT the leading "+" (its universal phone-auth convention) —
        // unlike every other phone column in this schema (visitors, blocked_people,
        // etc.), which this app always writes in "+91XXXXXXXXXX" form. Comparing
        // against the "+" form here would never match an existing profile.
        let targetProfileId: string;
        const { data: existingProfile } = await supabaseAdmin
            .from("profiles").select("id, full_name").eq("phone", e164.replace(/^\+/, "")).maybeSingle();

        if (existingProfile) {
            targetProfileId = existingProfile.id;
            if (full_name && !existingProfile.full_name) {
                await supabaseAdmin.from("profiles").update({ full_name }).eq("id", targetProfileId);
            }
        } else {
            const { data: created, error: createErr } = await supabaseAdmin.auth.admin.createUser({
                phone: e164,
                phone_confirm: true,
                user_metadata: full_name ? { full_name } : {}
            });
            if (createErr || !created?.user) {
                return jsonResponse({ error: createErr?.message || "Could not create the new member's account." }, 500);
            }
            targetProfileId = created.user.id;
        }

        // Admin-initiated membership skips the pending gate — the admin adding
        // someone by phone IS the approval, same trust level as clicking Approve
        // on a self-request.
        const { error: memberErr } = await supabaseAdmin.from("building_members").upsert({
            building_id,
            profile_id: targetProfileId,
            role,
            status: "approved",
            approved_by: user.id,
            approved_at: new Date().toISOString()
        }, { onConflict: "building_id,profile_id,role" });

        if (memberErr) return jsonResponse({ error: memberErr.message }, 500);

        return jsonResponse({ profile_id: targetProfileId, phone: e164 });
    } catch (err) {
        return jsonResponse({ error: String(err) }, 500);
    }
});
