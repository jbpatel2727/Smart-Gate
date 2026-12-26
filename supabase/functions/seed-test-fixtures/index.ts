// QA-ONLY. Bootstraps the 7 sample users + 2 sample buildings from the master
// test plan (section 3) into whichever project this is deployed to. This must
// NEVER be deployed to the live "smartgate" project — it creates real
// auth.users rows and is deliberately unauthenticated (there's no existing
// admin to call it as, since it IS the bootstrap). Idempotent: safe to call
// more than once, existing rows are left alone.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

function jsonResponse(obj: unknown, status = 200) {
    return new Response(JSON.stringify(obj), { status, headers: { "Content-Type": "application/json" } });
}

const DEMO_RESIDENCY_ID = "00000000-0000-0000-0000-000000000001";

const USERS = [
    { phone: "+919999900000", name: "Super Admin", superAdmin: true },
    { phone: "+919999900001", name: "Admin Patel" },
    { phone: "+919999900002", name: "Owner Shah" },
    { phone: "+919999900003", name: "Tenant Mehta" },
    { phone: "+919999900004", name: "Guard Singh" },
    { phone: "+919999900005", name: "Vendor Kumar" },
    { phone: "+919999900006", name: "Reception Desai" }
];

Deno.serve(async (req) => {
    try {
        const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
        const log: string[] = [];

        // ---------- Buildings ----------
        await admin.from("buildings").update({ name: "Demo Residency", join_code: "DEMO1234" }).eq("id", DEMO_RESIDENCY_ID);
        log.push("Demo Residency: name + join_code set.");

        let { data: hub } = await admin.from("buildings").select("id").eq("join_code", "HUB12345").maybeSingle();
        let hubId: string;
        if (hub) {
            hubId = hub.id;
            log.push("Demo Business Hub already existed.");
        } else {
            const { data: created, error } = await admin.from("buildings").insert({
                name: "Demo Business Hub", type: "commercial", address: "MG Road, Ahmedabad", join_code: "HUB12345"
            }).select("id").single();
            if (error) return jsonResponse({ error: `building: ${error.message}`, log }, 500);
            hubId = created.id;
            const { data: block } = await admin.from("blocks").insert({
                building_id: hubId, name: "Tower 1", kind: "tower", sort_order: 1
            }).select("id").single();
            await admin.from("units").insert([
                { building_id: hubId, block_id: block!.id, floor: "1", number: "G-01", kind: "shop", label: "Shop G-01" },
                { building_id: hubId, block_id: block!.id, floor: "2", number: "201", kind: "office", label: "Office 201" }
            ]);
            log.push("Demo Business Hub created with Tower 1 (1 shop + 1 office).");
        }

        // ---------- Look up Demo Residency's existing units for owner/tenant linkage ----------
        const { data: unitA101 } = await admin.from("units").select("id").eq("building_id", DEMO_RESIDENCY_ID).eq("label", "A-101").maybeSingle();
        const { data: unitB201 } = await admin.from("units").select("id").eq("building_id", DEMO_RESIDENCY_ID).eq("label", "B-201").maybeSingle();

        // ---------- Users ----------
        const profileIds: Record<string, string> = {};
        for (const u of USERS) {
            // profiles.phone mirrors auth.users.phone, which Supabase Auth always
            // stores without the leading "+" — must strip it to match.
            const { data: existing } = await admin.from("profiles").select("id").eq("phone", u.phone.replace(/^\+/, "")).maybeSingle();
            if (existing) {
                profileIds[u.phone] = existing.id;
                log.push(`${u.phone}: profile already existed.`);
                continue;
            }
            const { data: created, error } = await admin.auth.admin.createUser({
                phone: u.phone, phone_confirm: true, user_metadata: { full_name: u.name }
            });
            if (error || !created?.user) return jsonResponse({ error: `createUser ${u.phone}: ${error?.message}`, log }, 500);
            profileIds[u.phone] = created.user.id;
            if (u.superAdmin) await admin.from("profiles").update({ is_super_admin: true }).eq("id", created.user.id);
            log.push(`${u.phone}: created.`);
        }

        // ---------- Memberships ----------
        async function approve(phone: string, buildingId: string, role: string) {
            const { error } = await admin.from("building_members").upsert({
                building_id: buildingId, profile_id: profileIds[phone], role, status: "approved", approved_at: new Date().toISOString()
            }, { onConflict: "building_id,profile_id,role" });
            if (error) log.push(`membership ${phone}/${role}: ${error.message}`);
            else log.push(`${phone}: approved as ${role}.`);
        }

        await approve("+919999900001", DEMO_RESIDENCY_ID, "admin");
        await approve("+919999900002", DEMO_RESIDENCY_ID, "landlord");
        await approve("+919999900003", DEMO_RESIDENCY_ID, "tenant");
        await approve("+919999900004", DEMO_RESIDENCY_ID, "guard");
        await approve("+919999900005", DEMO_RESIDENCY_ID, "vendor");
        await approve("+919999900006", hubId, "staff");

        // ---------- Unit links (owner at A-101, tenant at B-201) ----------
        if (unitA101) {
            await admin.from("unit_members").upsert({
                unit_id: unitA101.id, profile_id: profileIds["+919999900002"], relation: "owner", is_primary: true
            }, { onConflict: "unit_id,profile_id" });
            log.push("Owner Shah linked to A-101.");
        }
        if (unitB201) {
            await admin.from("unit_members").upsert({
                unit_id: unitB201.id, profile_id: profileIds["+919999900003"], relation: "tenant", is_primary: true
            }, { onConflict: "unit_id,profile_id" });
            log.push("Tenant Mehta linked to B-201.");
        }

        // ---------- Vendor profile link (building_members role=vendor alone isn't
        // enough -- vendor.html/service-details.html look up the caller's job list
        // via vendors.profile_id, so without this row Vendor Kumar can log in but
        // sees "not linked to a vendor profile yet") ----------
        const { data: existingVendorRow } = await admin.from("vendors").select("id")
            .eq("building_id", DEMO_RESIDENCY_ID).eq("profile_id", profileIds["+919999900005"]).maybeSingle();
        if (!existingVendorRow) {
            const { error } = await admin.from("vendors").insert({
                building_id: DEMO_RESIDENCY_ID, name: "Vendor Kumar", phone: "+919999900005",
                categories: ["Plumber", "Electrician"], profile_id: profileIds["+919999900005"], active: true
            });
            if (error) log.push(`vendor profile link: ${error.message}`);
            else log.push("Vendor Kumar linked to a vendors row in Demo Residency.");
        } else {
            log.push("Vendor Kumar vendors row already existed.");
        }

        return jsonResponse({ ok: true, demo_residency_id: DEMO_RESIDENCY_ID, demo_business_hub_id: hubId, log });
    } catch (err) {
        return jsonResponse({ error: String(err) }, 500);
    }
});
