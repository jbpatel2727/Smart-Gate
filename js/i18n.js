// Loads one of lang/en.json, lang/gu.json, lang/hi.json and applies it to any element
// with a data-i18n="key" attribute. Persists the choice so the language switch sticks
// across pages without needing a server round-trip.

const STORAGE_KEY = "smartgate_lang";
const SUPPORTED = ["en", "gu", "hi"];

let activeStrings = {};

export function getLanguage() {
    const stored = localStorage.getItem(STORAGE_KEY);
    if (stored && SUPPORTED.includes(stored)) return stored;
    return window.SMARTGATE_CONFIG?.DEFAULT_LANGUAGE || "en";
}

export async function setLanguage(lang) {
    if (!SUPPORTED.includes(lang)) lang = "en";
    localStorage.setItem(STORAGE_KEY, lang);
    const res = await fetch(`/lang/${lang}.json`);
    activeStrings = await res.json();
    applyTranslations();
    document.documentElement.lang = lang;
    return activeStrings;
}

export function t(key, vars = {}) {
    let str = activeStrings[key] ?? key;
    for (const [k, v] of Object.entries(vars)) {
        str = str.replace(`{${k}}`, v);
    }
    return str;
}

export function applyTranslations(root = document) {
    root.querySelectorAll("[data-i18n]").forEach((el) => {
        const key = el.getAttribute("data-i18n");
        el.textContent = t(key);
    });
    root.querySelectorAll("[data-i18n-placeholder]").forEach((el) => {
        const key = el.getAttribute("data-i18n-placeholder");
        el.setAttribute("placeholder", t(key));
    });
}

// Call once per page before using t()/applyTranslations().
export async function initI18n() {
    return setLanguage(getLanguage());
}
