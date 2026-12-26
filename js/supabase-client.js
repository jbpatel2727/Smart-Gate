// Single shared Supabase client. Every page imports this instead of creating its own
// client, so auth session state is consistent across pages.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const cfg = window.SMARTGATE_CONFIG;
if (!cfg) {
    throw new Error("js/config.js must be loaded before js/supabase-client.js");
}

export const supabase = createClient(cfg.SUPABASE_URL, cfg.SUPABASE_PUBLISHABLE_KEY, {
    auth: {
        persistSession: true,
        autoRefreshToken: true,
        detectSessionInUrl: false
    }
});
