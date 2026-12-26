// Realtime "someone's at the gate" alert for residents, while the app is open
// in the foreground. Full ringing-when-the-app-is-closed needs push notifications
// (Firebase Cloud Messaging), which is Phase 4 — this is the foreground-only
// piece: a Supabase Realtime subscription on `visits`, relying on the existing
// visits_select RLS policy to make sure a client only ever receives rows for
// units they actually belong to (no extra server-side filtering needed here).
import { supabase } from "./supabase-client.js";

let ringInterval = null;
let audioCtx = null;

function startRingTone() {
    audioCtx = new (window.AudioContext || window.webkitAudioContext)();
    const oscillator = audioCtx.createOscillator();
    const gain = audioCtx.createGain();
    oscillator.type = "sine";
    oscillator.frequency.value = 880;
    gain.gain.value = 0;
    oscillator.connect(gain);
    gain.connect(audioCtx.destination);
    oscillator.start();

    let on = false;
    ringInterval = setInterval(() => {
        on = !on;
        gain.gain.setTargetAtTime(on ? 0.15 : 0, audioCtx.currentTime, 0.02);
    }, 400);

    return () => {
        clearInterval(ringInterval);
        ringInterval = null;
        oscillator.stop();
        audioCtx.close();
        audioCtx = null;
    };
}

let stopRinging = null;

export function stopVisitAlertRing() {
    if (stopRinging) {
        stopRinging();
        stopRinging = null;
    }
}

// Call once from a resident-facing page (society.html today; other resident
// pages can adopt this later). Redirects to visitor-approve.html the moment a
// new pending visit targeting one of the user's units arrives.
export async function initVisitAlerts() {
    const { data: { user } } = await supabase.auth.getUser();
    if (!user) return;

    const { data: myUnits } = await supabase.from("unit_members").select("unit_id").eq("profile_id", user.id);
    const myUnitIds = new Set((myUnits ?? []).map((u) => u.unit_id));
    if (myUnitIds.size === 0) return;

    supabase
        .channel("visit-alerts")
        .on("postgres_changes", { event: "INSERT", schema: "public", table: "visits" }, (payload) => {
            const visit = payload.new;
            if (visit.status !== "pending" || !myUnitIds.has(visit.unit_id)) return;
            stopRinging = startRingTone();
            window.location.href = `visitor-approve?visit=${visit.id}`;
        })
        .subscribe();
}
