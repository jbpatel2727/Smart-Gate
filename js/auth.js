// Phone + OTP auth and role resolution, shared by every page.
//
// Real SMS delivery requires an SMS provider (Twilio / MSG91 / etc.) configured in
// the Supabase Auth dashboard — that's a manual step for you, not something this
// code can do. Until it's configured, Supabase's test phone numbers work end-to-end
// for development (Authentication > Settings > Phone Auth > Test OTPs in the
// Supabase dashboard).
import { supabase } from "./supabase-client.js";
import { toE164 } from "./utils.js";

export async function sendOtp(rawPhone) {
    const phone = toE164(rawPhone);
    if (!phone) throw new Error("Enter a valid 10-digit mobile number.");
    const { error } = await supabase.auth.signInWithOtp({ phone });
    if (error) throw error;
    return phone;
}

export async function verifyOtp(phone, token) {
    const { data, error } = await supabase.auth.verifyOtp({ phone, token, type: "sms" });
    if (error) throw error;
    return data.session;
}

export async function getSession() {
    const { data } = await supabase.auth.getSession();
    return data.session;
}

export async function logout() {
    await supabase.auth.signOut();
    clearActiveBuilding();
    window.location.href = "index.html";
}

// Returns { profile, memberships } where memberships is every building_members row
// for the current user (any status), each joined with its building's name/type.
// Pages use this to decide: no rows -> "no building linked"; all pending -> "waiting
// for approval"; otherwise -> route to the right home screen per approved role.
export async function loadMyAccess() {
    const session = await getSession();
    if (!session) return null;

    const { data: profile, error: profileErr } = await supabase
        .from("profiles")
        .select("*")
        .eq("id", session.user.id)
        .single();
    if (profileErr) throw profileErr;

    const { data: memberships, error: memberErr } = await supabase
        .from("building_members")
        .select("id, role, status, building_id, buildings:building_id (id, name, type)")
        .eq("profile_id", session.user.id);
    if (memberErr) throw memberErr;

    return { profile, memberships: memberships ?? [] };
}

// Self-registers a pending membership request for a building. Always lands as
// status='pending' — RLS enforces this server-side too, so this is not the only
// thing standing between a request and real access. An admin must approve it.
export async function requestBuildingAccess(buildingId, role) {
    const session = await getSession();
    if (!session) throw new Error("Not signed in.");
    const { error } = await supabase.from("building_members").insert({
        building_id: buildingId,
        profile_id: session.user.id,
        role,
        status: "pending"
    });
    if (error) throw error;
}

export function homeUrlForRole(role, isSuperAdmin) {
    if (isSuperAdmin) return "admin.html";
    switch (role) {
        case "admin":
        case "committee":
            return "admin.html";
        case "guard":
            return "guard.html";
        case "vendor":
            return "vendor.html";
        default:
            return "society.html";
    }
}

// Call at the top of every protected page. Redirects to index.html if there is no
// session, so permission checks never rely on hiding buttons alone (section 14).
export async function requireSession() {
    const session = await getSession();
    if (!session) {
        window.location.href = "index.html";
        return null;
    }
    return session;
}

// --- Active building context ---
// A signed-in profile can belong to more than one building (section 7). Once
// index.html resolves which building/role the user is acting as for this visit,
// every other page needs that same context without re-querying building_members
// on every load — this is just the client-side "which building am I looking at"
// pointer, kept in localStorage. It is NOT a security boundary: every table's RLS
// still re-checks real membership server-side regardless of what's stored here.
const BUILDING_KEY = "smartgate_building_id";
const ROLE_KEY = "smartgate_role";

export function setActiveBuilding(buildingId, role) {
    localStorage.setItem(BUILDING_KEY, buildingId);
    localStorage.setItem(ROLE_KEY, role ?? "");
}

export function getActiveBuildingId() {
    return localStorage.getItem(BUILDING_KEY);
}

export function getActiveRole() {
    return localStorage.getItem(ROLE_KEY) || null;
}

export function clearActiveBuilding() {
    localStorage.removeItem(BUILDING_KEY);
    localStorage.removeItem(ROLE_KEY);
}

// Call at the top of pages that show one building's data (society.html,
// member.html, wings.html, ...). Redirects back to index.html if there's no
// session or no active building picked yet, so a page never renders with a
// missing/undefined building_id.
export async function requireActiveBuilding() {
    const session = await requireSession();
    if (!session) return null;
    const buildingId = getActiveBuildingId();
    if (!buildingId) {
        window.location.href = "index.html";
        return null;
    }
    return { session, buildingId, role: getActiveRole() };
}
