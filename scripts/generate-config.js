// Runs as Vercel's build command. Overwrites js/config.js from env vars so different
// Vercel environments (production / preview) can point at different Supabase projects.
// Falls back to the committed defaults already in js/config.js when an env var is unset,
// so local static-file serving (no build step) keeps working untouched.
const fs = require('fs');
const path = require('path');

const configPath = path.join(__dirname, '..', 'js', 'config.js');
const swPath = path.join(__dirname, '..', 'firebase-messaging-sw.js');

const url = process.env.SUPABASE_URL;
const key = process.env.SUPABASE_PUBLISHABLE_KEY;

if (!url || !key) {
    console.log('generate-config: SUPABASE_URL / SUPABASE_PUBLISHABLE_KEY not set, keeping committed js/config.js as-is.');
    process.exit(0);
}

const firebaseConfig = {
    apiKey: process.env.FIREBASE_API_KEY || "",
    authDomain: process.env.FIREBASE_AUTH_DOMAIN || "",
    projectId: process.env.FIREBASE_PROJECT_ID || "",
    storageBucket: process.env.FIREBASE_STORAGE_BUCKET || "",
    messagingSenderId: process.env.FIREBASE_MESSAGING_SENDER_ID || "",
    appId: process.env.FIREBASE_APP_ID || ""
};

const contents = `// Generated at build time from Vercel environment variables. Do not edit by hand —
// edit these values in the Vercel project settings instead.
window.SMARTGATE_CONFIG = {
    SUPABASE_URL: ${JSON.stringify(url)},
    SUPABASE_PUBLISHABLE_KEY: ${JSON.stringify(key)},
    DEFAULT_LANGUAGE: "en",
    TIMEZONE: "Asia/Kolkata",
    FIREBASE_CONFIG: ${JSON.stringify(firebaseConfig, null, 4).replace(/\n/g, "\n    ")},
    FIREBASE_VAPID_KEY: ${JSON.stringify(process.env.FIREBASE_VAPID_KEY || "")}
};
`;

fs.writeFileSync(configPath, contents);
console.log('generate-config: wrote js/config.js from environment variables.');

// firebase-messaging-sw.js can't read window.SMARTGATE_CONFIG (no DOM in a
// service worker), so its FIREBASE_CONFIG block is kept in sync here too.
const swContents = `// Generated at build time — see js/config.js's header for why this is separate.
import { initializeApp } from "https://www.gstatic.com/firebasejs/10.13.0/firebase-app.js";
import { getMessaging, onBackgroundMessage } from "https://www.gstatic.com/firebasejs/10.13.0/firebase-messaging-sw.js";

const FIREBASE_CONFIG = ${JSON.stringify(firebaseConfig, null, 4)};

if (FIREBASE_CONFIG.apiKey) {
    const app = initializeApp(FIREBASE_CONFIG);
    const messaging = getMessaging(app);

    onBackgroundMessage(messaging, (payload) => {
        const { title, body } = payload.notification || {};
        self.registration.showNotification(title || "SmartGate", {
            body: body || "",
            data: payload.data
        });
    });
}

self.addEventListener("notificationclick", (event) => {
    event.notification.close();
    const link = event.notification.data?.link || "/society.html";
    event.waitUntil(clients.openWindow(link));
});
`;

fs.writeFileSync(swPath, swContents);
console.log('generate-config: wrote firebase-messaging-sw.js from environment variables.');
