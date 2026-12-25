// No build step for this app, so Playwright's own webServer option just serves
// the repo root as static files — same as `npm run serve`.
const { defineConfig, devices } = require("@playwright/test");

module.exports = defineConfig({
    testDir: "./tests",
    fullyParallel: true,
    retries: 0,
    reporter: [["list"]],
    use: {
        baseURL: "http://localhost:5500",
        screenshot: "only-on-failure"
    },
    webServer: {
        command: "npx serve -l 5500 .",
        url: "http://localhost:5500",
        reuseExistingServer: true,
        timeout: 30000
    },
    // Every existing spec runs under Chromium (unchanged). *.ios.spec.js files
    // run under real WebKit (Safari's engine) + an iPhone device profile instead
    // of just a Chrome window sized like a phone, so they actually catch
    // Safari-specific rendering/JS quirks, not just a layout approximation.
    projects: [
        {
            name: "chromium",
            use: { ...devices["Desktop Chrome"] },
            testIgnore: /\.ios\.spec\.js$/
        },
        {
            name: "webkit-ios",
            use: { ...devices["iPhone 13"] },
            testMatch: /\.ios\.spec\.js$/
        }
    ]
});
