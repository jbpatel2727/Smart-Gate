// Shared helpers used across every page. Keeping these in one place is what fixes
// bug #5 (chat.html building message HTML with raw innerHTML) and bug #2
// (visitor.html WhatsApp links missing the country code) for every page at once,
// instead of patching each page's copy separately.

import { t } from "./i18n.js";

// Postgres raises these in English only (0016/0060's exception text). Map the
// known ones to a translated message so a non-English user sees something
// readable instead of raw server text; anything unrecognized still falls back
// to the raw message rather than a generic string, so unrelated bugs don't
// lose their real detail.
const DB_ERROR_PATTERNS = [
    [/unit does not belong to this building/i, "err_unit_wrong_building"],
    [/gate does not belong to this building/i, "err_gate_wrong_building"],
    [/Both people must be approved members of this building/i, "err_contact_not_same_building"],
    [/Vendors can contact only the office, guards and their own customers/i, "err_vendor_contact_restricted"],
    [/Invalid role for self-service join/i, "err_invalid_self_role"]
];

export function dbErrorMessage(err) {
    const raw = err?.message || "";
    for (const [pattern, key] of DB_ERROR_PATTERNS) {
        if (pattern.test(raw)) return t(key);
    }
    return raw || t("state_error");
}

export function escapeHtml(value) {
    if (value === null || value === undefined) return "";
    return String(value)
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;")
        .replace(/"/g, "&quot;")
        .replace(/'/g, "&#39;");
}

// Normalizes an Indian mobile number to bare 10 digits, stripping spaces, dashes,
// a leading +91/91/0. Returns null if it doesn't look like a valid 10-digit number.
export function normalizeIndianPhone(raw) {
    if (!raw) return null;
    let digits = String(raw).replace(/[^\d]/g, "");
    if (digits.length === 12 && digits.startsWith("91")) digits = digits.slice(2);
    if (digits.length === 11 && digits.startsWith("0")) digits = digits.slice(1);
    return digits.length === 10 ? digits : null;
}

export function toE164(raw) {
    const digits = normalizeIndianPhone(raw);
    return digits ? `+91${digits}` : null;
}

export function waLink(raw) {
    const digits = normalizeIndianPhone(raw);
    return digits ? `https://wa.me/91${digits}` : null;
}

export function telLink(raw) {
    const digits = normalizeIndianPhone(raw);
    return digits ? `tel:+91${digits}` : `tel:${raw}`;
}

const IST_FORMATTER = new Intl.DateTimeFormat("en-IN", {
    timeZone: "Asia/Kolkata",
    day: "2-digit",
    month: "short",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit"
});

// All timestamps are stored in UTC in the database; this is the one place that
// converts to Asia/Kolkata for display, so every page shows times consistently.
export function formatIST(isoString) {
    if (!isoString) return "-";
    return IST_FORMATTER.format(new Date(isoString));
}

export function showToast(message, variant = "default", duration = 2600) {
    let el = document.getElementById("sg-toast");
    if (!el) {
        el = document.createElement("div");
        el.id = "sg-toast";
        el.className = "toast";
        document.body.appendChild(el);
    }
    el.textContent = message;
    el.className = "toast show" + (variant === "error" ? " toast-error" : variant === "success" ? " toast-success" : "");
    clearTimeout(el._hideTimer);
    el._hideTimer = setTimeout(() => el.classList.remove("show"), duration);
}

export function renderLoading(container, rows = 3) {
    container.innerHTML = Array.from({ length: rows })
        .map(() => `<div class="skeleton" style="height:64px;margin-bottom:10px;"></div>`)
        .join("");
}

export function renderEmpty(container, message, icon = "fa-inbox") {
    container.innerHTML = `
        <div class="state-box">
            <i class="fa-solid ${icon}"></i>
            <p>${escapeHtml(message)}</p>
        </div>
    `;
}

export function renderError(container, message, onRetry) {
    container.innerHTML = `
        <div class="state-box error">
            <i class="fa-solid fa-triangle-exclamation"></i>
            <p>${escapeHtml(message)}</p>
            ${onRetry ? `<button class="btn btn-primary" id="sg-retry-btn" style="margin-top:10px;width:auto;padding:8px 16px;">Retry</button>` : ""}
        </div>
    `;
    if (onRetry) {
        const btn = container.querySelector("#sg-retry-btn");
        if (btn) btn.addEventListener("click", onRetry);
    }
}

const AVATAR_COLORS = ["#2563eb", "#16a34a", "#ff7e00", "#9333ea", "#0d9488", "#dc2626", "#0369a1"];

function hashString(str) {
    let hash = 0;
    for (let i = 0; i < str.length; i++) hash = (hash * 31 + str.charCodeAt(i)) >>> 0;
    return hash;
}

// No member/profile photos exist yet (no Storage bucket until visitor photos land
// in Phase 3), so every member list renders an initials avatar instead of a
// broken/missing <img>. Color is derived from the name so the same person always
// gets the same color across pages.
export function initialsAvatarHtml(name, sizePx = 44) {
    const safe = (name || "?").trim();
    const parts = safe.split(/\s+/).filter(Boolean);
    const initials = ((parts[0]?.[0] ?? "") + (parts[1]?.[0] ?? "")).toUpperCase() || "?";
    const color = AVATAR_COLORS[hashString(safe) % AVATAR_COLORS.length];
    return `<div class="avatar-circle" style="width:${sizePx}px;height:${sizePx}px;background:${color};font-size:${Math.round(sizePx * 0.38)}px;">${escapeHtml(initials)}</div>`;
}

export function isOnline() {
    return navigator.onLine;
}

window.addEventListener("offline", () => showToast("You're offline. Changes will sync when connection returns.", "error", 4000));
window.addEventListener("online", () => showToast("Back online.", "success"));

// Shared ringtone (Web Audio oscillator, no audio file needed) — used by
// visitor-approve.html's listener and by incoming/outgoing call screens so
// every "someone wants your attention" moment sounds consistent.
let _ringCtx = null;
let _ringInterval = null;

export function startRingtone() {
    stopRingtone();
    _ringCtx = new (window.AudioContext || window.webkitAudioContext)();
    const oscillator = _ringCtx.createOscillator();
    const gain = _ringCtx.createGain();
    oscillator.type = "sine";
    oscillator.frequency.value = 880;
    gain.gain.value = 0;
    oscillator.connect(gain);
    gain.connect(_ringCtx.destination);
    oscillator.start();
    let on = false;
    _ringInterval = setInterval(() => {
        on = !on;
        gain.gain.setTargetAtTime(on ? 0.15 : 0, _ringCtx.currentTime, 0.02);
    }, 400);
}

export function stopRingtone() {
    if (_ringInterval) {
        clearInterval(_ringInterval);
        _ringInterval = null;
    }
    if (_ringCtx) {
        _ringCtx.close();
        _ringCtx = null;
    }
}
