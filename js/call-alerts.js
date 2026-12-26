// Realtime "someone is calling you" redirect, mirroring js/visit-alerts.js.
// Simpler than the visitor alert: the calls_select RLS policy already restricts
// delivery to rows where you're the caller/callee/building admin, so no extra
// client-side filtering is needed beyond checking it's actually ringing and for
// you specifically (not the caller's own insert event echoing back, and not a
// building-admin-visible call meant for someone else).
import { supabase } from "./supabase-client.js";

export async function initCallAlerts() {
    const { data: { user } } = await supabase.auth.getUser();
    if (!user) return;

    supabase
        .channel("call-alerts")
        .on("postgres_changes", { event: "INSERT", schema: "public", table: "calls" }, (payload) => {
            const call = payload.new;
            if (call.status !== "ringing" || call.callee_id !== user.id) return;
            window.location.href = `call?call=${call.id}&role=callee`;
        })
        .subscribe();
}
