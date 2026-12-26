// Shared helpers for starting a 1:1 conversation or call with another profile —
// used by chat.html, message.html, and visitor-approve.html's "Call Guard".
import { notify } from "./push.js";

// conversations.member_a is always the lexicographically smaller uuid (enforced
// by a check constraint), so two people never end up with two separate threads
// depending on who messaged whom first.
export async function getOrCreateConversation(supabase, buildingId, myId, otherId) {
    const [memberA, memberB] = [myId, otherId].sort();

    const { data: existing } = await supabase
        .from("conversations")
        .select("id")
        .eq("building_id", buildingId)
        .eq("member_a", memberA)
        .eq("member_b", memberB)
        .maybeSingle();
    if (existing) return existing.id;

    const { data: created, error } = await supabase
        .from("conversations")
        .insert({ building_id: buildingId, member_a: memberA, member_b: memberB })
        .select("id")
        .single();
    if (error) throw error;
    return created.id;
}

export async function startCall(supabase, buildingId, calleeId, callType = "voice") {
    const { data: { user } } = await supabase.auth.getUser();
    const callId = crypto.randomUUID();
    const { error } = await supabase.from("calls").insert({
        id: callId,
        building_id: buildingId,
        caller_id: user.id,
        callee_id: calleeId,
        call_type: callType,
        room_name: `call-${callId}`,
        status: "ringing"
    });
    if (error) throw error;

    notify("call_ringing", callId);

    return callId;
}
