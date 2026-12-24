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
const normalized = context.normalizePayload(JSON.stringify({
  ok: true,
  activeEmail: "user0@example.com",
  autoSwitched: true,
  switchReason: "R".repeat(80),
  switchedFrom: "a".repeat(300) + "@example.com",
  allExhausted: false,
  accounts: hugeAccounts,
}));
assert.equal(normalized.accounts.length, 50);
assert.equal(normalized.accounts[0].label.length, 40);
assert.equal(normalized.accounts[0].tier.length, 24);
assert.equal(normalized.accounts[0].fiveHourRemaining, 100);
assert.equal(normalized.accounts[0].weeklyRemaining, 0);
assert.equal(normalized.autoSwitched, true);
assert.equal(normalized.switchReason.length, 32);
assert.equal(normalized.switchedFrom.length, 254);
assert.equal(normalized.allExhausted, false);

const badPayload = context.normalizePayload("{not-json");
assert.equal(badPayload.autoSwitched, false);
assert.equal(badPayload.switchReason, "");
assert.equal(badPayload.switchedFrom, "");
assert.equal(badPayload.allExhausted, false);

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

// 4. Quota expiration, staleness, and age formatting.
const tFn = (key) => {
  const template = String(enJson[key] ?? key);
  return Object.assign(template, {
    arg(val) {
      return template.replace("%1", String(val));
    },
  });
};
const fmtNum = (n) => String(n);
const baseNow = Date.parse("2026-12-20T12:00:00Z");

assert.equal(context.isIsoExpired("2026-12-20T11:59:59Z", baseNow), true);
assert.equal(context.isIsoExpired("2026-12-20T12:00:00Z", baseNow), true);
assert.equal(context.isIsoExpired("2026-12-20T12:00:01Z", baseNow), false);
assert.equal(context.isIsoExpired("", baseNow), false);
assert.equal(context.isIsoExpired("invalid", baseNow), false);

const halfExpired = {
  fiveHourRemaining: 0,
  fiveHourResetsAt: "2026-12-20T10:00:00Z",
  weeklyRemaining: 72,
  weeklyResetsAt: "2026-12-27T10:00:00Z",
  quotaFetchedAtMs: baseNow - 30 * 60000,
};
assert.equal(context.minQuotaPct(halfExpired, baseNow), 72);
assert.equal(context.formatQuotaLine(halfExpired, tFn, fmtNum, baseNow), "7d 72%");

const allExpired = {
  fiveHourRemaining: 0,
  fiveHourResetsAt: "2026-12-20T10:00:00Z",
  weeklyRemaining: 10,
  weeklyResetsAt: "2026-12-20T11:00:00Z",
  quotaFetchedAtMs: baseNow - 2 * 3600000,
};
assert.equal(context.minQuotaPct(allExpired, baseNow), null);
assert.equal(String(context.formatQuotaLine(allExpired, tFn, fmtNum, baseNow)), enJson["panel.quotaResetPending"]);

const noQuota = {
  fiveHourRemaining: null,
  fiveHourResetsAt: "",
  weeklyRemaining: null,
  weeklyResetsAt: "",
  quotaFetchedAtMs: 0,
};
assert.equal(context.formatQuotaLine(noQuota, tFn, fmtNum, baseNow), "");

assert.equal(context.isQuotaStale(0, baseNow), false);
assert.equal(context.isQuotaStale(baseNow - 3599999, baseNow), false);
assert.equal(context.isQuotaStale(baseNow - 3600000, baseNow), true);

assert.equal(context.formatQuotaAge(0, baseNow, tFn, fmtNum), "");
assert.equal(String(context.formatQuotaAge(baseNow - 5000, baseNow, tFn, fmtNum)), "now");
assert.equal(context.formatQuotaAge(baseNow - 5 * 60000, baseNow, tFn, fmtNum), "5m ago");
assert.equal(context.formatQuotaAge(baseNow - 3 * 3600000, baseNow, tFn, fmtNum), "3h ago");
assert.equal(context.formatQuotaAge(baseNow - 2 * 86400000, baseNow, tFn, fmtNum), "2d ago");

console.log("Model.js & UI safety tests passed!");
