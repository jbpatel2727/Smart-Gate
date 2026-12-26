// Push notification registration (Firebase Cloud Messaging). Every function
// here degrades quietly when FIREBASE_CONFIG isn't filled in yet (js/config.js),
// so the rest of the app works unaffected before you've created a Firebase
// project — see README "Phase 4" for exact setup steps.
import { supabase } from "./supabase-client.js";
import { showToast } from "./utils.js";

const FIREBASE_SDK_VERSION = "10.13.0";

export function isPushConfigured() {
    return !!window.SMARTGATE_CONFIG?.FIREBASE_CONFIG?.apiKey;
}

export function isNotificationGranted() {
    return typeof Notification !== "undefined" && Notification.permission === "granted";
}

// Requests permission, registers the service worker, gets an FCM token, and
// saves it to device_tokens so the send-push Edge Function can find it later.
// Returns true on success, false otherwise (always with a toast explaining why).
export async function enableNotifications() {
    if (!isPushConfigured()) {
        showToast("Push notifications aren't set up for this app yet.", "error");
        return false;
    }
    if (!("serviceWorker" in navigator) || !("Notification" in window)) {
        showToast("This browser doesn't support push notifications.", "error");
        return false;
    }

    const permission = await Notification.requestPermission();
    if (permission !== "granted") {
        showToast("Notification permission was not granted.", "error");
        return false;
    }

    try {
        const { initializeApp } = await import(`https://www.gstatic.com/firebasejs/${FIREBASE_SDK_VERSION}/firebase-app.js`);
        const { getMessaging, getToken } = await import(`https://www.gstatic.com/firebasejs/${FIREBASE_SDK_VERSION}/firebase-messaging.js`);

        const app = initializeApp(window.SMARTGATE_CONFIG.FIREBASE_CONFIG);
        const messaging = getMessaging(app);
        const registration = await navigator.serviceWorker.register("/firebase-messaging-sw.js", { type: "module" });

        const token = await getToken(messaging, {
            vapidKey: window.SMARTGATE_CONFIG.FIREBASE_VAPID_KEY,
            serviceWorkerRegistration: registration
        });

        if (!token) {
            showToast("Could not get a notification token from this browser.", "error");
            return false;
        }

        const { data: { user } } = await supabase.auth.getUser();
        const { error } = await supabase
            .from("device_tokens")
            .upsert({ profile_id: user.id, token, platform: "web" }, { onConflict: "profile_id,token" });

        if (error) {
            showToast(error.message, "error");
            return false;
        }

        showToast("Notifications enabled.", "success");
        return true;
    } catch (err) {
        showToast(err.message || "Could not enable notifications.", "error");
        return false;
    }
}

// Best-effort call to the send-push Edge Function. Never throws — a failed or
// not-yet-configured push should never block the gate workflow that triggered it.
//
// Only ever sends an event type + the id of the record the notification is
// about (MEDIUM, reported directly by the user: the function used to accept
// a raw target/title/body straight from the client, so any approved member
// — including a vendor — could send arbitrary text to any unit in their
// building). The server looks the record up itself, checks the caller's own
// role against that specific event, and writes the actual notification text
// — the client never controls what a notification says or who receives it
// beyond naming which record it's about.
export async function notify(eventType, recordId) {
    try {
        await supabase.functions.invoke("send-push", { body: { event_type: eventType, record_id: recordId } });
    } catch {
        // Silently ignored — see comment above.
    }
}
