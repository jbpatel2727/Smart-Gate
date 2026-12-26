// Public runtime config — safe to ship to the browser (RLS protects the data, not this file).
// Local dev uses these committed defaults. On Vercel, scripts/generate-config.js overwrites
// this file at build time from the SUPABASE_URL / SUPABASE_PUBLISHABLE_KEY env vars, so
// staging and production can point at different Supabase projects without editing code.
window.SMARTGATE_CONFIG = {
    // TEMPORARY for QA browser testing only — points at smartgate-qa-test, not
    // live. Reverted back to the live project's values once testing is done.
    SUPABASE_URL: "https://qlriwijpenewvkmoqlxo.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "sb_publishable_sGcxFKFUITC1wRyBUHhhiw_LOc1ZM53",
    DEFAULT_LANGUAGE: "en",
    TIMEZONE: "Asia/Kolkata",
    // Public Firebase Web config (not secret — same trust level as the Supabase
    // anon key above). Empty until you create a Firebase project; js/push.js
    // checks for FIREBASE_CONFIG.apiKey and no-ops quietly until it's filled in,
    // so the rest of the app works unaffected either way.
    FIREBASE_CONFIG: {
        apiKey: "",
        authDomain: "",
        projectId: "",
        storageBucket: "",
        messagingSenderId: "",
        appId: ""
    },
    FIREBASE_VAPID_KEY: ""
};
