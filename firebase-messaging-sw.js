// Background push receiver. Must live at the site root (Firebase's default
// expected path) and be registered with { type: "module" } so it can use real
// import statements instead of importScripts.
//
// Service workers have no DOM, so this can't read window.SMARTGATE_CONFIG —
// scripts/generate-config.js rewrites the FIREBASE_CONFIG block below from the
// same FIREBASE_* env vars it uses for js/config.js at Vercel build time. Keep
// both in sync if you ever edit this by hand for local testing.
import { initializeApp } from "https://www.gstatic.com/firebasejs/10.13.0/firebase-app.js";
import { getMessaging, onBackgroundMessage } from "https://www.gstatic.com/firebasejs/10.13.0/firebase-messaging-sw.js";

const FIREBASE_CONFIG = {
    apiKey: "",
    authDomain: "",
    projectId: "",
    storageBucket: "",
    messagingSenderId: "",
    appId: ""
};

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
    const link = event.notification.data?.link || "/society";
    event.waitUntil(clients.openWindow(link));
});
