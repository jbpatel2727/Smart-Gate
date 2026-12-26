// Mints a LiveKit access token for a call room. Never done client-side — this is
// exactly the "Create call tokens only on the server" requirement from section 2,
// since the LiveKit API secret must never reach the browser.
//
// Hand-rolls the HS256 JWT LiveKit expects (header/claims documented at
// https://docs.livekit.io/home/get-started/authentication/) with Web Crypto,
// rather than pulling in the livekit-server-sdk package, for the same
// dependency-risk-in-Deno reasoning as send-push's FCM token exchange.
//
// Request body: { call_id: string }. Verifies the caller is actually the caller
// or callee of that `calls` row before issuing a token for its room — knowing a
// call id is not enough to join someone else's call.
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

function base64UrlEncode(input: string | Uint8Array): string {
    const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
    let binary = "";
    for (const b of bytes) binary += String.fromCharCode(b);
    return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function signHmacSha256(data: string, secret: string): Promise<string> {
    const key = await crypto.subtle.importKey(
        "raw",
        new TextEncoder().encode(secret),
        { name: "HMAC", hash: "SHA-256" },
        false,
        ["sign"]
    );
    const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data));
    return base64UrlEncode(new Uint8Array(signature));
}

async function createLiveKitToken(
    apiKey: string,
    apiSecret: string,
    opts: { identity: string; name?: string; room: string; ttlSeconds?: number }
): Promise<string> {
    const now = Math.floor(Date.now() / 1000);
    const header = { alg: "HS256", typ: "JWT" };
    const payload = {
        iss: apiKey,
        sub: opts.identity,
        name: opts.name,
        nbf: now - 10,
        exp: now + (opts.ttlSeconds ?? 3600),
        video: { room: opts.room, roomJoin: true, canPublish: true, canSubscribe: true }
    };
    const unsigned = `${base64UrlEncode(JSON.stringify(header))}.${base64UrlEncode(JSON.stringify(payload))}`;
    const signature = await signHmacSha256(unsigned, apiSecret);
    return `${unsigned}.${signature}`;
}

Deno.serve(async (req) => {
    if (req.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: CORS_HEADERS });
    }
    try {
        const { call_id } = await req.json();
        if (!call_id) return jsonResponse({ error: "call_id is required" }, 400);

        const authHeader = req.headers.get("Authorization") ?? "";
        const supabaseUser = createClient(
            Deno.env.get("SUPABASE_URL")!,
            Deno.env.get("SUPABASE_ANON_KEY")!,
            { global: { headers: { Authorization: authHeader } } }
        );
        const { data: { user } } = await supabaseUser.auth.getUser();
        if (!user) return jsonResponse({ error: "Not authenticated" }, 401);

        const supabaseAdmin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
        const { data: call } = await supabaseAdmin.from("calls").select("*").eq("id", call_id).maybeSingle();
        if (!call) return jsonResponse({ error: "Call not found" }, 404);
        if (call.caller_id !== user.id && call.callee_id !== user.id) {
            return jsonResponse({ error: "You are not a participant of this call" }, 403);
        }

        const apiKey = Deno.env.get("LIVEKIT_API_KEY");
        const apiSecret = Deno.env.get("LIVEKIT_API_SECRET");
        const livekitUrl = Deno.env.get("LIVEKIT_URL");
        if (!apiKey || !apiSecret || !livekitUrl) {
            return jsonResponse({ error: "LiveKit is not configured on the server yet." }, 200);
        }

        const { data: profile } = await supabaseAdmin.from("profiles").select("full_name").eq("id", user.id).maybeSingle();
        const token = await createLiveKitToken(apiKey, apiSecret, {
            identity: user.id,
            name: profile?.full_name ?? undefined,
            room: call.room_name
        });

        return jsonResponse({ token, url: livekitUrl });
    } catch (err) {
        return jsonResponse({ error: String(err) }, 500);
    }
});
