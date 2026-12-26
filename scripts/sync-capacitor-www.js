// Capacitor's `npx cap sync` copies whatever capacitor.config.json's webDir points
// at, with no built-in ignore file (unlike Vercel, which hosts the repo root
// directly). Pointing webDir at the repo root would also copy node_modules,
// .git, supabase/, and the android/ project itself into the APK. So this copies
// only the real web assets into www/, which is what webDir actually points at.
// Run this before every `npx cap sync android`.
const fs = require("fs");
const path = require("path");

const root = path.join(__dirname, "..");
const dest = path.join(root, "www");

const copyDirs = ["css", "js", "lang"];
const copyExtraFiles = ["firebase-messaging-sw.js"];
// Superseded mockup duplicates called out in the original spec as "do not use".
const excludeHtml = new Set(["member2.html", "visitor2.html"]);

fs.rmSync(dest, { recursive: true, force: true });
fs.mkdirSync(dest, { recursive: true });

function copyDir(relDir) {
    const srcDir = path.join(root, relDir);
    const destDir = path.join(dest, relDir);
    fs.mkdirSync(destDir, { recursive: true });
    for (const entry of fs.readdirSync(srcDir, { withFileTypes: true })) {
        if (entry.isDirectory()) {
            copyDir(path.join(relDir, entry.name));
        } else {
            fs.copyFileSync(path.join(srcDir, entry.name), path.join(destDir, entry.name));
        }
    }
}

let htmlCount = 0;
for (const entry of fs.readdirSync(root, { withFileTypes: true })) {
    if (entry.isFile() && entry.name.endsWith(".html") && !excludeHtml.has(entry.name)) {
        fs.copyFileSync(path.join(root, entry.name), path.join(dest, entry.name));
        htmlCount++;
    }
}

for (const dir of copyDirs) {
    if (fs.existsSync(path.join(root, dir))) copyDir(dir);
}

for (const file of copyExtraFiles) {
    if (fs.existsSync(path.join(root, file))) fs.copyFileSync(path.join(root, file), path.join(dest, file));
}

console.log(`sync-capacitor-www: copied ${htmlCount} HTML files + ${copyDirs.join(", ")} + ${copyExtraFiles.join(", ")} into www/`);
