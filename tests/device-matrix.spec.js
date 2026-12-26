// Visual device-matrix check for the 9 pages touched in this round:
// index, guard-entry, visitor, society, vehicle, complaint, chat, message,
// service-details -- at a "mobile" width and a "laptop" width.
//
// Runs under the "chromium" project (see playwright.config.js). The matching
// real-Safari-engine run of the same pages is tests/device-matrix.ios.spec.js,
// under the "webkit-ios" project.
//
// Runs directly against smartgate-qa-test using the same Supabase test-OTP
// phone numbers used throughout this QA pass. Never run against the live project.
const { test, expect } = require("@playwright/test");

const SUPABASE_URL = "https://qlriwijpenewvkmoqlxo.supabase.co";
const ANON_KEY = "sb_publishable_sGcxFKFUITC1wRyBUHhhiw_LOc1ZM53";
const STORAGE_KEY = "sb-qlriwijpenewvkmoqlxo-auth-token";
const BUILDING_ID = "00000000-0000-0000-0000-000000000001";

const ADMIN_PHONE = "919999900001";
const OWNER_PHONE = "919999900002";
const GUARD_PHONE = "919999900004";

async function mintSession(phone) {
    await fetch(`${SUPABASE_URL}/auth/v1/otp`, {
        method: "POST",
        headers: { apikey: ANON_KEY, "Content-Type": "application/json" },
        body: JSON.stringify({ phone })
    });
    const r = await fetch(`${SUPABASE_URL}/auth/v1/verify`, {
        method: "POST",
        headers: { apikey: ANON_KEY, "Content-Type": "application/json" },
        body: JSON.stringify({ phone, token: "123456", type: "sms" })
    });
    const session = await r.json();
    if (!session.access_token) throw new Error(`Could not mint a session for ${phone}: ${JSON.stringify(session)}`);
    return session;
}

async function signIn(page, session, role) {
    await page.addInitScript(
        ({ storageKey, session, buildingId, role }) => {
            localStorage.setItem(storageKey, JSON.stringify(session));
            localStorage.setItem("smartgate_building_id", buildingId);
            localStorage.setItem("smartgate_role", role);
        },
        { storageKey: STORAGE_KEY, session, buildingId: BUILDING_ID, role }
    );
}

async function restQuery(session, path) {
    const r = await fetch(`${SUPABASE_URL}/rest/v1/${path}`, {
        headers: { apikey: ANON_KEY, Authorization: `Bearer ${session.access_token}` }
    });
    return r.json();
}

const VIEWPORTS = [
    { name: "mobile-390x844", width: 390, height: 844 },
    { name: "laptop-1280x800", width: 1280, height: 800 }
];

// Supabase's phone-OTP endpoint rate-limits rapid-fire requests -- minting a
// fresh session per test (18 tests x fullyParallel) trips it. Mint each
// distinct persona's session exactly once here and reuse the same session
// object everywhere below instead.
let vendorProfileId;
let serviceRequestId;
const sessions = {};

test.beforeAll(async () => {
    const adminSession = await mintSession(ADMIN_PHONE);
    sessions[OWNER_PHONE] = await mintSession(OWNER_PHONE);
    sessions[GUARD_PHONE] = await mintSession(GUARD_PHONE);

    // vendors is admin/vendor-self only (0050) -- an owner's session can't read it.
    const vendors = await restQuery(adminSession, `vendors?building_id=eq.${BUILDING_ID}&select=profile_id&profile_id=not.is.null&limit=1`);
    vendorProfileId = vendors?.[0]?.profile_id;
    if (!vendorProfileId) throw new Error("No vendor with a linked profile found in Demo Residency -- fixture problem.");

    // Fetched with the OWNER's own session (not admin) so RLS guarantees this is
    // a request Owner Shah can actually open -- admin can see requests Owner
    // can't, which would render service-details.html's cards permanently empty.
    const requests = await restQuery(sessions[OWNER_PHONE], `service_requests?select=id&order=created_at.desc&limit=1`);
    serviceRequestId = requests?.[0]?.id;
    if (!serviceRequestId) throw new Error("No service_requests row visible to Owner Shah found -- fixture problem.");
});

const PAGES = [
    {
        name: "index",
        url: () => "/index",
        session: null,
        selector: "#sendOtpBtn"
    },
    {
        name: "guard-entry",
        url: () => "/guard-entry",
        session: { phone: GUARD_PHONE, role: "guard" },
        selector: "#typeGrid .type-btn"
    },
    {
        name: "visitor",
        url: () => "/visitor",
        session: { phone: OWNER_PHONE, role: "landlord" },
        selector: "#addPassBtn"
    },
    {
        name: "society",
        url: () => "/society",
        session: { phone: OWNER_PHONE, role: "landlord" },
        selector: "#sosBtn"
    },
    {
        name: "vehicle",
        url: () => "/vehicle",
        session: { phone: OWNER_PHONE, role: "landlord" },
        selector: "#addVehicleBtn"
    },
    {
        name: "complaint",
        url: () => "/complaint",
        session: { phone: OWNER_PHONE, role: "landlord" },
        selector: "#descInput"
    },
    {
        name: "chat",
        // Extensionless on purpose -- "page.html?query=" silently loses its
        // query string against this dev server (same root cause as bug #31 in
        // TEST-REPORT.md), same as every real in-app link already avoids.
        url: () => `/chat?to=${vendorProfileId}`,
        session: { phone: OWNER_PHONE, role: "landlord" },
        selector: "#userName",
        notSelector: "Loading..."
    },
    {
        name: "message",
        url: () => "/message",
        session: { phone: OWNER_PHONE, role: "landlord" },
        selector: "#callGateBtn"
    },
    {
        name: "service-details",
        url: () => `/service-details?id=${serviceRequestId}`,
        session: { phone: OWNER_PHONE, role: "landlord" },
        selector: "#descText"
    }
];

// "serial" also pins every test in this file to a single worker -- with
// fullyParallel:true (the global default), beforeAll otherwise re-runs once
// per worker assigned to this file, re-minting sessions each time and
// tripping Supabase's phone-OTP rate limit.
test.describe.configure({ mode: "serial" });

for (const vp of VIEWPORTS) {
    for (const p of PAGES) {
        test(`${p.name}.html renders correctly at ${vp.name}`, async ({ page }) => {
            if (p.session) {
                await signIn(page, sessions[p.session.phone], p.session.role);
            }
            await page.setViewportSize({ width: vp.width, height: vp.height });
            await page.goto(p.url());
            await expect(page.locator(p.selector).first()).toBeVisible({ timeout: 10000 });
            if (p.notSelector) {
                await expect(page.locator(p.selector).first()).not.toHaveText(p.notSelector, { timeout: 10000 });
            }
            await page.screenshot({ path: `test-results/screens/device-matrix/${p.name}-${vp.name}.png`, fullPage: true });
        });
    }
}
