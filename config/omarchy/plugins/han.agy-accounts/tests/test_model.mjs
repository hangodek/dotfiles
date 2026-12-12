import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const pluginDir = path.resolve(import.meta.dirname, "..");
const rawJs = fs.readFileSync(path.join(pluginDir, "Model.js"), "utf8");
const runnableJs = rawJs.replace(/^\.pragma\s+library\s*/m, "");

const context = {};
vm.createContext(context);
vm.runInContext(runnableJs, context);

// 1. Markup-shaped input must be neutralized before reaching AutoText sinks.
const tracker = '<img src="https://example.invalid/tracker">Work\n\x00';
const clean = context.neutralizeMarkup(tracker);
assert.equal(clean.includes("<"), false);
assert.equal(clean.includes(">"), false);
assert.equal(clean.includes("\n"), false);
assert.equal(clean.includes("\x00"), false);

// 2. Payload normalization bounds collections, string lengths, and percentages.
const hugeAccounts = Array.from({ length: 80 }, (_, idx) => ({
  email: `user${idx}@example.com`,
  label: "L".repeat(100),
  tier: "T".repeat(100),
  active: idx === 0,
  fiveHourRemaining: 140,
  weeklyRemaining: -20,
}));
const normalized = context.normalizePayload(JSON.stringify({ ok: true, activeEmail: "user0@example.com", accounts: hugeAccounts }));
assert.equal(normalized.accounts.length, 50);
assert.equal(normalized.accounts[0].label.length, 40);
assert.equal(normalized.accounts[0].tier.length, 24);
assert.equal(normalized.accounts[0].fiveHourRemaining, 100);
assert.equal(normalized.accounts[0].weeklyRemaining, 0);

// 3. Verify BarWidget.qml has no raw Text elements without PlainText (via local PlainText component)
// and neutralizes dynamic tooltipText sinks.
const qml = fs.readFileSync(path.join(pluginDir, "BarWidget.qml"), "utf8");
assert.match(qml, /component PlainText:\s*Text\s*\{[\s\S]*textFormat:\s*Text\.PlainText/);
assert.equal(/\bText\s*\{/.test(qml.replace(/component PlainText:\s*Text\s*\{/, "")), false);
assert.match(qml, /tooltipText:\s*root\.buildTooltip\(\)/);
assert.match(qml, /Model\.neutralizeMarkup\(/);

const enJson = JSON.parse(fs.readFileSync(path.join(pluginDir, "i18n/en.json"), "utf8"));
for (const m of qml.matchAll(/strings\.tn?\(\s*"([^"]+)"/g)) {
  assert.ok(m[1] in enJson, `Missing i18n key in en.json: ${m[1]}`);
}

console.log("Model.js & UI safety tests passed!");
