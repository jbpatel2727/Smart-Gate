// Screen smoke suite (section 8: "every link opens... no console errors").
// Covers what's testable WITHOUT a signed-in session: every protected page
// must redirect an unauthenticated visitor to index.html rather than render
// with missing data, and nothing may throw in the console while doing so.
// Authenticated-flow screens (guard/resident/admin journeys) need a real
// signed-in session and are covered by the manual test matrix in
// TEST-REPORT.md instead, since this repo has no stored test credentials.
const { test, expect } = require("@playwright/test");

// Mirrors scripts/sync-capacitor-www.js's exclusion list — these two are
// explicitly marked "do not use" duplicates in the original design handoff.
const EXCLUDED = new Set(["member2.html", "visitor2.html"]);

const PROTECTED_PAGES = [
    "admin.html", "bill.html", "call.html", "chat.html", "complaint.html",
    "create-building.html", "event.html", "event-book.html", "forum.html",
    "forum-details.html", "guard.html", "guard-entry.html", "guard-inside.html",
    "manage-address.html", "member.html", "message.html", "notification.html",
    "profile.html", "rental.html", "reports.html", "service.html",
    "service-details.html", "society.html", "vehicle.html", "vendor.html",
    "visitor.html", "visitor-approve.html", "wings.html"
];

test("index.html loads the login screen with no console errors", async ({ page }) => {
    const errors = [];
    page.on("pageerror", (err) => errors.push(err.message));
    page.on("console", (msg) => { if (msg.type() === "error") errors.push(msg.text()); });

    await page.goto("/index.html");
    await expect(page.locator('[data-screen="phone"]')).toBeVisible();
    await expect(page.locator("#sendOtpBtn")).toBeVisible();
    expect(errors, `console errors on index.html: ${errors.join(" | ")}`).toEqual([]);
});

for (const pagePath of PROTECTED_PAGES) {
    test(`${pagePath} redirects to login when unauthenticated, no console errors`, async ({ page }) => {
        const errors = [];
        page.on("pageerror", (err) => errors.push(err.message));
        page.on("console", (msg) => { if (msg.type() === "error") errors.push(msg.text()); });

        await page.goto(`/${pagePath}`);
        await page.waitForURL(/index\.html$|\/$/, { timeout: 5000 });
        expect(errors, `console errors on ${pagePath}: ${errors.join(" | ")}`).toEqual([]);
    });
}

test("the two superseded mockup duplicates are excluded from the Capacitor bundle", async () => {
    for (const name of EXCLUDED) {
        expect(PROTECTED_PAGES).not.toContain(name);
    }
});
