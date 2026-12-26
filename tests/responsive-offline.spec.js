// Section 8/14: responsive layout across real device widths, and the
// guard-entry offline queue -> online sync round trip. Both need a real
// signed-in session and (for offline) actual network-level disconnection,
// neither of which the manual browser-automation pass used elsewhere in this
// QA round can do (it can't resize its shared window or flip network state) --
// this is exactly the "what your browser cannot do" gap Playwright fills.
//
// Runs directly against smartgate-qa-test using the same Supabase test-OTP
// phone numbers used throughout this QA pass. Never run against the live
// project.
const { test, expect } = require("@playwright/test");
const path = require("path");

const SUPABASE_URL = "https://qlriwijpenewvkmoqlxo.supabase.co";
const ANON_KEY = "sb_publishable_sGcxFKFUITC1wRyBUHhhiw_LOc1ZM53";
const STORAGE_KEY = "sb-qlriwijpenewvkmoqlxo-auth-token";
const BUILDING_ID = "00000000-0000-0000-0000-000000000001";

const GUARD_PHONE = "919999900004";
const OWNER_PHONE = "919999900002";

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
    { name: "360x740", width: 360, height: 740 },
    { name: "390x844", width: 390, height: 844 },
    { name: "480x854", width: 480, height: 854 },
    { name: "768x1024", width: 768, height: 1024 },
    { name: "1280x800", width: 1280, height: 800 }
];

for (const vp of VIEWPORTS) {
    test(`society.html renders correctly at ${vp.name}`, async ({ page }) => {
        const session = await mintSession(OWNER_PHONE);
        await signIn(page, session, "landlord");
        await page.setViewportSize({ width: vp.width, height: vp.height });
        await page.goto("/society.html");
        await expect(page.locator("#sosBtn")).toBeVisible();
        await page.screenshot({ path: `test-results/screens/society-${vp.name}.png`, fullPage: true });
    });

    test(`guard-entry.html renders correctly at ${vp.name}`, async ({ page }) => {
        const session = await mintSession(GUARD_PHONE);
        await signIn(page, session, "guard");
        await page.setViewportSize({ width: vp.width, height: vp.height });
        await page.goto("/guard-entry.html");
        await expect(page.locator("#typeGrid .type-btn").first()).toBeVisible();
        await page.screenshot({ path: `test-results/screens/guard-entry-${vp.name}.png`, fullPage: true });
    });
}

test("guard-entry offline queue syncs exactly once when back online — no entry lost or duplicated", async ({ page, context }) => {
    const session = await mintSession(GUARD_PHONE);
    await signIn(page, session, "guard");
    await page.setViewportSize({ width: 390, height: 844 });

    const marker = `Offline QA ${Date.now()}`;

    await page.goto("/guard-entry.html");
    await expect(page.locator("#typeGrid .type-btn").first()).toBeVisible();
    // init() still has an in-flight loadUnits() network call after the type grid
    // renders -- wait for it to actually finish before cutting the network, or
    // unitSelect never gets populated and the rest of the form can't proceed.
    await expect(page.locator("#unitSelect option").first()).toBeAttached();

    // Go offline BEFORE submitting -- this is the actual condition under test.
    await context.setOffline(true);

    await page.locator('.type-btn[data-type="guest"]').click();
    await page.locator("#phoneInput").fill("9876501234");
    await page.locator("#nameInput").fill(marker);
    await page.locator("#toPhotoBtn").click();

    await page.locator("#fileFallbackBtn").click();
    await page.setInputFiles("#fileFallback", path.join(__dirname, "fixtures", "test-photo.jpg"));
    await expect(page.locator("#submitEntryBtn")).toBeEnabled();
    await page.locator("#submitEntryBtn").click();

    // Queued locally -- the "no connection" step, never the waiting/result step.
    await expect(page.locator('[data-step="offline"]')).toHaveClass(/active/);
    await page.screenshot({ path: "test-results/screens/guard-entry-offline-queued.png" });

    // Confirm nothing reached the server while offline.
    const whileOffline = await restQuery(session, `visits?visitor_name=eq.${encodeURIComponent(marker)}&select=id`);
    expect(whileOffline).toEqual([]);

    // Back online -- the app's own 'online' listener (js/offline-queue.js) should
    // replay the queued record automatically, with no reload and no user action.
    await context.setOffline(false);
    await page.evaluate(() => window.dispatchEvent(new Event("online")));
    await expect(page.locator(".toast, #toastContainer .toast").first()).toBeVisible({ timeout: 10000 }).catch(() => {});

    // Poll the DB directly rather than trusting the toast alone.
    let synced = [];
    for (let i = 0; i < 20; i++) {
        synced = await restQuery(session, `visits?visitor_name=eq.${encodeURIComponent(marker)}&select=id,status`);
        if (synced.length > 0) break;
        await page.waitForTimeout(500);
    }
    expect(synced.length, "the offline entry should have synced exactly once").toBe(1);

    // Fire the online event again (simulating a flaky connection re-triggering
    // sync, or the user reopening the app) -- the queue should now be empty, so
    // this must be a no-op, not a second insert of the same visit.
    await page.evaluate(() => window.dispatchEvent(new Event("online")));
    await page.waitForTimeout(1500);
    const afterSecondSync = await restQuery(session, `visits?visitor_name=eq.${encodeURIComponent(marker)}&select=id`);
    expect(afterSecondSync.length, "re-triggering sync must not create a duplicate entry").toBe(1);
    expect(afterSecondSync[0].id).toBe(synced[0].id);
});
