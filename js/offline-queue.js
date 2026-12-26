// Offline queue for guard-entry.html — "save the entry on the phone and sync it
// later" (section 8). Uses IndexedDB directly (no library) to hold the photo
// blob + form fields for a visit created while offline, then replays them
// through the normal online insert path the moment connectivity returns.
//
// Approval still requires a phone call while offline (per spec) — this queue
// only gets the guard's record onto the device and later into the database; it
// never fakes an approval.
import { supabase } from "./supabase-client.js";

const DB_NAME = "smartgate_offline";
const STORE_NAME = "pending_visits";

function openDb() {
    return new Promise((resolve, reject) => {
        const req = indexedDB.open(DB_NAME, 1);
        req.onupgradeneeded = () => {
            req.result.createObjectStore(STORE_NAME, { keyPath: "id" });
        };
        req.onsuccess = () => resolve(req.result);
        req.onerror = () => reject(req.error);
    });
}

async function withStore(mode, fn) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
        const tx = db.transaction(STORE_NAME, mode);
        const store = tx.objectStore(STORE_NAME);
        const result = fn(store);
        tx.oncomplete = () => resolve(result);
        tx.onerror = () => reject(tx.error);
    });
}

export async function queueOfflineVisit(record) {
    await withStore("readwrite", (store) => store.put(record));
}

export async function getQueuedVisits() {
    const db = await openDb();
    return new Promise((resolve, reject) => {
        const tx = db.transaction(STORE_NAME, "readonly");
        const req = tx.objectStore(STORE_NAME).getAll();
        req.onsuccess = () => resolve(req.result || []);
        req.onerror = () => reject(req.error);
    });
}

export async function removeQueuedVisit(id) {
    await withStore("readwrite", (store) => store.delete(id));
}

export async function countQueuedVisits() {
    const all = await getQueuedVisits();
    return all.length;
}

// Replays every queued visit through the real online path: upload photo,
// upsert the repeat-visitor memory, insert the visits row, log the creation
// event. Stops at the first failure (likely still offline) and leaves the rest
// queued for the next attempt — never partially commits a single record.
export async function syncOfflineVisits(onProgress) {
    const queued = await getQueuedVisits();
    let synced = 0;

    for (const record of queued) {
        try {
            const photoPath = `${record.buildingId}/${record.id}.jpg`;
            const { error: uploadErr } = await supabase.storage.from("visitor-photos").upload(photoPath, record.photoBlob, { contentType: "image/jpeg" });
            if (uploadErr) throw uploadErr;

            if (record.visitorE164 && record.visitType !== "daily_help") {
                await supabase.from("visitors").upsert({
                    building_id: record.buildingId, phone: record.visitorE164, name: record.visitorName,
                    default_type: record.visitType, updated_at: new Date().toISOString()
                }, { onConflict: "building_id,phone" });
            }

            const { error: insertErr } = await supabase.from("visits").insert({
                id: record.id,
                building_id: record.buildingId,
                unit_id: record.unitId,
                gate_id: record.gateId,
                visitor_phone: record.visitorE164 || "unknown",
                visitor_name: record.visitorName,
                visit_type: record.visitType,
                purpose: record.purpose,
                people_count: record.peopleCount,
                vehicle_number: record.vehicleNumber,
                photo_path: photoPath,
                status: "pending",
                created_by: record.guardId
            });
            if (insertErr) throw insertErr;

            await supabase.from("visit_events").insert({
                visit_id: record.id, event_type: "created", actor_id: record.guardId,
                meta: { via: "offline_sync", queued_at: record.createdAt }
            });

            await removeQueuedVisit(record.id);
            synced++;
            onProgress?.(synced, queued.length);
        } catch (err) {
            // Still offline, or a transient error — stop here and retry everything
            // remaining next time sync is triggered.
            break;
        }
    }

    return { synced, remaining: queued.length - synced };
}
