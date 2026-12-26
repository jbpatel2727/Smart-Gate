// Sends a push notification to one or more profiles via FCM's HTTP v1 API.
// Full rationale for this version's design (CORS, the two caller trust
// levels, the dropped unit_members embed, the single-target-type rule) is in
// TEST-REPORT.md and the migration history -- kept short here on purpose,
// this function has repeatedly hit a deploy-size limit with a long header.
//
// Two trust levels: (1) the visit_approvals phone-notification trigger
// (0039), authenticated via X-Trigger-Secret against a Supabase Vault
// secret, may pass target/title/body directly; (2) the app, which must
// present a real user JWT and may only send { event_type, record_id } --
// this function looks up the record, checks the caller's role against that
// specific event, and writes the title/body itself.
//
// Requires the FCM_SERVICE_ACCOUNT_JSON secret; soft-fails with "not
// configured yet" until it's set.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const CORS_HEADERS = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-trigger-secret",
    "Access-Control-Allow-Methods": "POST, OPTIONS"
};

function jsonResponse(obj: unknown, status = 200) {
    return new Response(JSON.stringify(obj), { status, headers: { "Content-Type": "application/json", ...CORS_HEADERS } });
}

// Every DB call in this file goes through this -- never destructure {data}
// alone and default to [] on a missing `error` check. A failed query must
// never look identical to "the query succeeded and found nothing."
async function q<T>(promise: PromiseLike<{ data: T; error: { message: string } | null }>): Promise<T> {
    const { data, error } = await promise;
    if (error) {
        console.error("send-push query failed:", error.message);
        throw new Error(error.message);
    }
    return data;
}

const TARGET_KEYS = ["unit_id", "building_admins_of", "building_roles_of", "profile_ids"] as const;
type Target = { unit_id?: string; building_admins_of?: string; building_roles_of?: { building_id: string; roles: string[] }; profile_ids?: string[] };

function validateSingleTarget(target: Target): string | null {
    const present = TARGET_KEYS.filter((k) => target?.[k] !== undefined && target?.[k] !== null);
    if (present.length !== 1) return `Exactly one target type is required (got ${present.length}: ${present.join(", ") || "none"})`;
    return null;
}

async function isApprovedWithRole(admin: ReturnType<typeof createClient>, profileId: string | null, buildingId: string, roles: string[]): Promise<boolean> {
    if (!profileId) return false;
    const rows = await q(
        admin.from("building_members").select("role").eq("building_id", buildingId).eq("profile_id", profileId).eq("status", "approved").in("role", roles)
    );
    return (rows as unknown[]).length > 0;
}

// ---------- event_type -> {target, title, body, data}, server-authored only ----------
async function resolveEvent(
    admin: ReturnType<typeof createClient>,
    eventType: string,
    recordId: string,
    callerProfileId: string | null
): Promise<{ target: Target; title: string; body: string; data: Record<string, string> } | { error: string; status: number }> {
    switch (eventType) {
        case "delivery_arrived":
        case "visitor_waiting": {
            const visit = await q(
                admin.from("visits").select("unit_id, building_id, company, visitor_name, visit_type").eq("id", recordId).maybeSingle()
            );
            if (!visit) return { error: "Visit not found", status: 404 };
            if (!(await isApprovedWithRole(admin, callerProfileId, visit.building_id, ["guard", "admin", "committee"]))) {
                return { error: "Not authorized for this event", status: 403 };
            }
            if (eventType === "delivery_arrived") {
                return {
                    target: { unit_id: visit.unit_id }, title: "Delivery arrived",
                    body: `Your ${visit.company} delivery has arrived at the gate.`, data: { link: "/visitor" }
                };
            }
            return {
                target: { unit_id: visit.unit_id }, title: "Visitor at the gate",
                body: `${visit.visitor_name} (${visit.visit_type}) is waiting for your approval.`,
                data: { link: `/visitor-approve?visit=${recordId}` }
            };
        }
        case "visitor_waiting_escalation": {
            const visit = await q(admin.from("visits").select("building_id, visitor_name").eq("id", recordId).maybeSingle());
            if (!visit) return { error: "Visit not found", status: 404 };
            if (!(await isApprovedWithRole(admin, callerProfileId, visit.building_id, ["guard", "admin", "committee"]))) {
                return { error: "Not authorized for this event", status: 403 };
            }
            return {
                target: { building_admins_of: visit.building_id }, title: "Visitor waiting 2+ minutes",
                body: `${visit.visitor_name} has been waiting at the gate with no response from the unit.`,
                data: { link: `/visitor-approve?visit=${recordId}` }
            };
        }
        case "sos_alert": {
            const alert = await q(admin.from("sos_alerts").select("building_id, unit_id, raised_by").eq("id", recordId).maybeSingle());
            if (!alert) return { error: "SOS alert not found", status: 404 };
            if (alert.raised_by !== callerProfileId) return { error: "Not authorized for this event", status: 403 };
            const unit = await q(admin.from("units").select("label, number").eq("id", alert.unit_id).maybeSingle());
            return {
                target: { building_roles_of: { building_id: alert.building_id, roles: ["guard", "admin", "committee"] } },
                title: "🚨 SOS ALERT", body: `Unit ${unit?.label || unit?.number} needs help immediately.`, data: { link: "/guard" }
            };
        }
        case "chat_message": {
            const msg = await q(admin.from("messages").select("sender_id, conversation_id, body, photo_path").eq("id", recordId).maybeSingle());
            if (!msg) return { error: "Message not found", status: 404 };
            if (msg.sender_id !== callerProfileId) return { error: "Not authorized for this event", status: 403 };
            const convo = await q(admin.from("conversations").select("member_a, member_b").eq("id", msg.conversation_id).maybeSingle());
            if (!convo) return { error: "Conversation not found", status: 404 };
            const recipient = convo.member_a === callerProfileId ? convo.member_b : convo.member_a;
            const sender = await q(admin.from("profiles").select("full_name").eq("id", callerProfileId).maybeSingle());
            return {
                target: { profile_ids: [recipient] }, title: sender?.full_name ?? "New message",
                body: msg.body || "📷 Photo", data: { link: `/chat?to=${callerProfileId}` }
            };
        }
        case "call_ringing": {
            const call = await q(admin.from("calls").select("caller_id, callee_id, call_type").eq("id", recordId).maybeSingle());
            if (!call) return { error: "Call not found", status: 404 };
            if (call.caller_id !== callerProfileId) return { error: "Not authorized for this event", status: 403 };
            return {
                target: { profile_ids: [call.callee_id] },
                title: call.call_type === "video" ? "Incoming video call" : "Incoming call",
                body: "Tap to answer.", data: { link: `/call?call=${recordId}&role=callee` }
            };
        }
        case "service_request_update": {
            const sr = await q(
                admin.from("service_requests")
                    .select("building_id, created_by, status, rating, confirmed_at, vendors(profile_id)")
                    .eq("id", recordId).maybeSingle()
            );
            if (!sr) return { error: "Service request not found", status: 404 };
            const vendorProfileId = (sr.vendors as { profile_id: string | null } | null)?.profile_id ?? null;
            const authorized = callerProfileId === sr.created_by
                || callerProfileId === vendorProfileId
                || (await isApprovedWithRole(admin, callerProfileId, sr.building_id, ["admin", "committee"]));
            if (!authorized) return { error: "Not authorized for this event", status: 403 };

            if (sr.status === "cancelled") {
                return { target: { profile_ids: [sr.created_by] }, title: "Request cancelled", body: "Your service request was cancelled.", data: {} };
            }
            if (["accepted", "on_the_way", "in_progress"].includes(sr.status)) {
                return { target: { profile_ids: [sr.created_by] }, title: "Request update", body: `Your service request is now "${sr.status}".`, data: {} };
            }
            if (sr.status === "completed" && !sr.confirmed_at) {
                return { target: { profile_ids: [sr.created_by] }, title: "Job completed", body: "Your service request is marked completed — please confirm.", data: {} };
            }
            if (sr.status === "confirmed") {
                if (!vendorProfileId) return { error: "No vendor on this service request", status: 400 };
                return { target: { profile_ids: [vendorProfileId] }, title: "Job confirmed", body: `Your work was confirmed with a ${sr.rating}-star rating.`, data: {} };
            }
            if (sr.status === "assigned") {
                if (!vendorProfileId) return { error: "No vendor on this service request", status: 400 };
                return { target: { profile_ids: [vendorProfileId] }, title: "New job assigned", body: "You've been assigned a new service request.", data: { link: `/service-details?id=${recordId}` } };
            }
            return { error: `No notification is defined for status "${sr.status}"`, status: 400 };
        }
        default:
            return { error: `Unknown event_type: ${eventType}`, status: 400 };
    }
}

function base64UrlEncode(input: string | Uint8Array): string {
    const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
    let binary = "";
    for (const b of bytes) binary += String.fromCharCode(b);
    return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
    const b64 = pem
        .replace(/-----BEGIN PRIVATE KEY-----/, "")
        .replace(/-----END PRIVATE KEY-----/, "")
        .replace(/\s+/g, "");
    const binary = atob(b64);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return bytes.buffer;
}

async function getAccessToken(serviceAccount: { client_email: string; private_key: string }): Promise<string> {
    const header = { alg: "RS256", typ: "JWT" };
    const now = Math.floor(Date.now() / 1000);
    const claim = {
        iss: serviceAccount.client_email,
        scope: "https://www.googleapis.com/auth/firebase.messaging",
        aud: "https://oauth2.googleapis.com/token",
        iat: now,
        exp: now + 3600
    };
    const unsigned = `${base64UrlEncode(JSON.stringify(header))}.${base64UrlEncode(JSON.stringify(claim))}`;

    const cryptoKey = await crypto.subtle.importKey(
        "pkcs8",
        pemToArrayBuffer(serviceAccount.private_key),
        { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
        false,
        ["sign"]
    );
    const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", cryptoKey, new TextEncoder().encode(unsigned));
    const jwt = `${unsigned}.${base64UrlEncode(new Uint8Array(signature))}`;

    const res = await fetch("https://oauth2.googleapis.com/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: `grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer&assertion=${jwt}`
    });
    const resJson = await res.json();
    if (!res.ok) throw new Error(`Token exchange failed: ${JSON.stringify(resJson)}`);
    return resJson.access_token;
}

async function sendToToken(
    accessToken: string,
    projectId: string,
    token: string,
    title: string,
    body: string,
    data: Record<string, string>
) {
    const res = await fetch(`https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`, {
        method: "POST",
        headers: { "Content-Type": "application/json", Authorization: `Bearer ${accessToken}` },
        body: JSON.stringify({
            message: {
                token,
                notification: { title, body },
                data,
                webpush: { fcm_options: { link: data?.link || "/" } }
            }
        })
    });
    return res.ok;
}

Deno.serve(async (req) => {
    if (req.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    try {
        const body = await req.json();
        const supabaseAdmin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

        // ---------- authenticate the caller ----------
        const expectedTriggerSecret = await q(supabaseAdmin.rpc("get_vault_secret", { p_name: "send_push_trigger_secret" })) as unknown as string | null;
        const providedTriggerSecret = req.headers.get("x-trigger-secret");
        const isServerCall = !!expectedTriggerSecret && !!providedTriggerSecret && providedTriggerSecret === expectedTriggerSecret;

        let callerProfileId: string | null = null;
        if (!isServerCall) {
            const jwt = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
            if (!jwt) return jsonResponse({ error: "Unauthorized" }, 401);
            const { data: userData, error: userErr } = await supabaseAdmin.auth.getUser(jwt);
            if (userErr || !userData?.user) return jsonResponse({ error: "Unauthorized" }, 401);
            callerProfileId = userData.user.id;
        }

        // ---------- resolve target/title/body ----------
        let target: Target, title: string, bodyText: string, data: Record<string, string>;

        if (isServerCall) {
            if (!body.target || !body.title || !body.body) return jsonResponse({ error: "target, title, and body are required" }, 400);
            ({ target, title, body: bodyText, data } = body);
        } else {
            const { event_type, record_id } = body;
            if (!event_type || !record_id) return jsonResponse({ error: "event_type and record_id are required" }, 400);
            const resolved = await resolveEvent(supabaseAdmin, event_type, record_id, callerProfileId);
            if ("error" in resolved) return jsonResponse({ error: resolved.error }, resolved.status);
            ({ target, title, body: bodyText, data } = resolved);
        }

        const targetError = validateSingleTarget(target);
        if (targetError) return jsonResponse({ error: targetError }, 400);

        // ---------- resolve target -> profile_ids (only approved members) ----------
        let profileIds: string[] = [];

        if (target.unit_id) {
            const unit = await q(supabaseAdmin.from("units").select("building_id").eq("id", target.unit_id).maybeSingle());
            if (unit) {
                const members = await q(supabaseAdmin.from("unit_members").select("profile_id").eq("unit_id", target.unit_id));
                const candidateIds = (members as { profile_id: string }[]).map((m) => m.profile_id);
                if (candidateIds.length > 0) {
                    const approved = await q(
                        supabaseAdmin.from("building_members").select("profile_id")
                            .eq("building_id", unit.building_id).eq("status", "approved").in("profile_id", candidateIds)
                    );
                    profileIds.push(...(approved as { profile_id: string }[]).map((r) => r.profile_id));
                }
            }
        } else if (target.building_admins_of) {
            const rows = await q(
                supabaseAdmin.from("building_members").select("profile_id")
                    .eq("building_id", target.building_admins_of).eq("status", "approved").in("role", ["admin", "committee"])
            );
            profileIds.push(...(rows as { profile_id: string }[]).map((r) => r.profile_id));
        } else if (target.building_roles_of) {
            const rows = await q(
                supabaseAdmin.from("building_members").select("profile_id")
                    .eq("building_id", target.building_roles_of.building_id).eq("status", "approved").in("role", target.building_roles_of.roles)
            );
            profileIds.push(...(rows as { profile_id: string }[]).map((r) => r.profile_id));
        } else if (target.profile_ids) {
            profileIds.push(...target.profile_ids);
        }

        profileIds = [...new Set(profileIds)];
        if (profileIds.length === 0) return jsonResponse({ sent: 0, message: "No target profiles." });

        const tokenRows = await q(supabaseAdmin.from("device_tokens").select("token").in("profile_id", profileIds));
        if (!tokenRows || (tokenRows as unknown[]).length === 0) {
            return jsonResponse({ sent: 0, recipients: profileIds.length, message: "No registered devices for these profiles yet." });
        }

        const fcmConfigRaw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
        if (!fcmConfigRaw) return jsonResponse({ sent: 0, recipients: profileIds.length, message: "Push not configured yet (FCM_SERVICE_ACCOUNT_JSON not set)." });

        const serviceAccount = JSON.parse(fcmConfigRaw);
        const accessToken = await getAccessToken(serviceAccount);

        let sent = 0;
        let failed = 0;
        for (const { token } of tokenRows as { token: string }[]) {
            const ok = await sendToToken(accessToken, serviceAccount.project_id, token, title, bodyText, data ?? {});
            if (ok) sent++;
            else failed++;
        }

        return jsonResponse({ sent, failed, recipients: profileIds.length });
    } catch (err) {
        console.error("send-push error:", err);
        return jsonResponse({ error: String(err) }, 500);
    }
});
