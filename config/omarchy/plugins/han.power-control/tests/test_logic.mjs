import assert from "node:assert/strict";
import fs from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";
import vm from "node:vm";

const pluginDir = path.resolve(import.meta.dirname, "..");
const rawJs = fs.readFileSync(path.join(pluginDir, "PowerLogic.js"), "utf8");
const runnableJs = rawJs.replace(/^\.pragma\s+library\s*/m, "");

const context = {};
vm.createContext(context);
vm.runInContext(runnableJs, context);

const tmpCjs = path.join("/tmp", `powerlogic-test-${process.pid}.cjs`);
fs.writeFileSync(tmpCjs, runnableJs);
let cjsExports;
try {
  const require = createRequire(import.meta.url);
  cjsExports = require(tmpCjs);
} finally {
  fs.rmSync(tmpCjs, { force: true });
}
assert.ok(cjsExports.PRESETS && cjsExports.evaluateFanCurve);

// 1. Markup neutralization & label sanitization
const malicious = '<img src="https://example.invalid/x">eth0\n\r\t\x00';
const clean = context.neutralizeMarkup(malicious);
assert.equal(clean.includes("<"), false);
assert.equal(clean.includes(">"), false);
assert.equal(clean.includes("\n"), false);
assert.equal(clean.includes("\r"), false);
assert.equal(clean.includes("\x00"), false);
assert.ok(clean.includes("&lt;img"));

const sanitized = context.sanitizeLabel("  <script>\npanafan\tpwr  ", 14);
assert.equal(sanitized.includes("\n"), false);
assert.equal(sanitized.includes("\t"), false);
assert.ok(sanitized.length <= 14);

// 2. Presets validity (CF-FV1 PL2 hw min is 35W)
for (const key of ["silent", "cool", "studio", "max"]) {
  const p = context.PRESETS[key];
  assert.ok(p, `missing preset ${key}`);
  assert.equal(p.id, key);
  assert.equal(p.fanMode, "custom");
  assert.ok(p.pl1W >= 7 && p.pl1W <= 28);
  assert.ok(p.pl2W >= 35 && p.pl2W >= p.pl1W && p.pl2W <= 60);
}

// 3. Discovery parser
const discRaw = [
  "cpu_temp\t/sys/class/hwmon/hwmon8/temp1_input",
  "cooling_cur\t/sys/class/thermal/cooling_device0/cur_state",
  "cooling_max\t/sys/class/thermal/cooling_device0/max_state",
  "cooling_aux_cur\t/sys/class/thermal/cooling_device1/cur_state",
  "cooling_aux_max\t/sys/class/thermal/cooling_device1/max_state",
  "rapl_pl1\t/sys/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw",
  "rapl_pl2\t/sys/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw",
  "dptf_pl1_min\t/sys/bus/pci/devices/0000:00:04.0/power_limits/power_limit_0_min_uw",
  "dptf_pl1_max\t/sys/bus/pci/devices/0000:00:04.0/power_limits/power_limit_0_max_uw",
  "dptf_pl2_min\t/sys/bus/pci/devices/0000:00:04.0/power_limits/power_limit_1_min_uw",
  "dptf_pl2_max\t/sys/bus/pci/devices/0000:00:04.0/power_limits/power_limit_1_max_uw",
  "ac_online\t/sys/class/power_supply/AC/online",
  "bat_status\t/sys/class/power_supply/BAT1/status",
  "has_panafan\t1",
  "has_root_helper\t1"
].join("\n");
const disc = context.parseDiscovery(discRaw);
assert.equal(disc.cpuTempPath, "/sys/class/hwmon/hwmon8/temp1_input");
assert.equal(disc.coolingCurPath, "/sys/class/thermal/cooling_device0/cur_state");
assert.equal(disc.coolingMaxPath, "/sys/class/thermal/cooling_device0/max_state");
assert.equal(disc.coolingAuxCurPath, "/sys/class/thermal/cooling_device1/cur_state");
assert.equal(disc.coolingAuxMaxPath, "/sys/class/thermal/cooling_device1/max_state");
assert.equal(disc.raplPl1Path, "/sys/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw");
assert.equal(disc.raplPl2Path, "/sys/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw");
assert.equal(disc.hasPanafan, true);
assert.equal(disc.hasRootHelper, true);

const discEmpty = context.parseDiscovery("");
assert.equal(discEmpty.coolingAuxCurPath, "");
assert.equal(discEmpty.coolingAuxMaxPath, "");

// 4. panafanpwr status parsing (JSON and key:value text)
const psJson = context.parsePanafanStatus(JSON.stringify({
  ok: true,
  item: "status",
  value: { mode: "perf", fan: "override:56", system_power_profile: "performance" }
}));
assert.deepEqual({ mode: psJson.mode, fan: psJson.fan, systemProfile: psJson.systemProfile }, {
  mode: "perf",
  fan: "override:56",
  systemProfile: "performance"
});

const psText = context.parsePanafanStatus("mode: eco\nfan: auto:cool\nsystem_power_profile: balanced\n");
assert.deepEqual({ mode: psText.mode, fan: psText.fan, systemProfile: psText.systemProfile }, {
  mode: "eco",
  fan: "auto:cool",
  systemProfile: "balanced"
});

// 5. RAPL clamping (pl2 >= pl1 and hw bounds)
const r1 = context.clampRaplLimits(3, 25);
assert.equal(r1.pl1W, 7);
assert.equal(r1.pl2W, 35);

const r2 = context.clampRaplLimits(25, 20, { minPl1W: 7, maxPl1W: 28, minPl2W: 15, maxPl2W: 60 });
assert.equal(r2.pl1W, 25);
assert.equal(r2.pl2W, 25);

const r3 = context.clampRaplLimits(99, 99);
assert.equal(r3.pl1W, 28);
assert.equal(r3.pl2W, 60);

// 6. Fan speed step-2 snapping
assert.equal(context.snapFanSpeed(-5), 0);
assert.equal(context.snapFanSpeed(0), 0);
assert.equal(context.snapFanSpeed(29), 30);
assert.equal(context.snapFanSpeed(31), 32);
assert.equal(context.snapFanSpeed(50), 50);
assert.equal(context.snapFanSpeed(108), 100);

// 7. 4-point curve normalization
assert.equal(context.DEFAULT_CURVE.length, 4);
const norm = context.normalizeCurvePoints([
  { temp: 20, speed: 3 },
  { temp: 35, speed: 31 },
  { temp: 95, speed: 81 },
  { temp: 99, speed: 120 }
]);
assert.equal(norm.length, 4);
for (let i = 0; i < norm.length; i++) {
  assert.ok(norm[i].temp >= 35 && norm[i].temp <= 95);
  assert.equal(norm[i].speed % 2, 0);
  if (i > 0) assert.ok(norm[i].temp > norm[i - 1].temp);
}

// 8. Piecewise linear 4-point fan curve evaluation + hysteresis
const curve = context.DEFAULT_CURVE;
const evIdle = context.evaluateFanCurve(50, curve, -1, -1, 3);
assert.equal(evIdle.changed, true);
assert.equal(evIdle.speedPct, 0);
assert.equal(evIdle.nextPeakTempC, 50);

const evSpinUp = context.evaluateFanCurve(56, curve, 0, 50, 3);
assert.equal(evSpinUp.changed, true);
assert.equal(evSpinUp.speedPct, 30);
assert.equal(evSpinUp.nextPeakTempC, 56);

const evUp = context.evaluateFanCurve(68, curve, 30, 56, 3);
assert.equal(evUp.changed, true);
assert.equal(evUp.speedPct, 60);
assert.equal(evUp.nextPeakTempC, 68);

const evMax = context.evaluateFanCurve(75, curve, 60, 68, 3);
assert.equal(evMax.changed, true);
assert.equal(evMax.speedPct, 100);
assert.equal(evMax.nextPeakTempC, 75);

const evHold = context.evaluateFanCurve(66, curve, 60, 68, 3);
assert.equal(evHold.changed, false);
assert.equal(evHold.speedPct, 60);
assert.equal(evHold.nextPeakTempC, 68);

const evDrop = context.evaluateFanCurve(65, curve, 60, 68, 3);
assert.equal(evDrop.changed, true);
assert.equal(evDrop.speedPct, 52);
assert.equal(evDrop.nextPeakTempC, 65);

const evZeroHold = context.evaluateFanCurve(54, curve, 30, 56, 3);
assert.equal(evZeroHold.changed, false);
assert.equal(evZeroHold.speedPct, 30);

const evZeroDrop = context.evaluateFanCurve(53, curve, 30, 56, 3);
assert.equal(evZeroDrop.changed, true);
assert.equal(evZeroDrop.speedPct, 0);

// 9. State serialization roundtrip & safety
const serialized = context.serializeState({
  activePreset: "studio",
  fanMode: "custom",
  manualFanPct: 55,
  pl1W: 22,
  pl2W: 45,
  curvePoints: curve
});
const restored = context.parseSavedState(serialized);
assert.equal(restored.valid, true);
assert.equal(restored.activePreset, "studio");
assert.equal(restored.fanMode, "custom");
assert.equal(restored.manualFanPct, 56);
assert.equal(restored.pl1W, 22);
assert.equal(restored.pl2W, 45);
assert.equal(restored.curvePoints.length, 4);

const corrupt = context.parseSavedState('{"activePreset":"<bad>","fanMode":"<evil>","pl1W":999}');
assert.equal(corrupt.valid, true);
assert.equal(corrupt.activePreset, "");
assert.equal(corrupt.fanMode, "cool");
assert.equal(corrupt.pl1W, 28);

const mismatchedPreset = context.parseSavedState('{"activePreset":"max","fanMode":"cool","pl1W":28,"pl2W":60}');
assert.equal(mismatchedPreset.valid, true);
assert.equal(mismatchedPreset.activePreset, "");
assert.equal(mismatchedPreset.fanMode, "cool");

// 10. Translation key & PlainText coverage in Panel.qml
const qml = fs.readFileSync(path.join(pluginDir, "Panel.qml"), "utf8");
const en = JSON.parse(fs.readFileSync(path.join(pluginDir, "i18n/en.json"), "utf8"));
const id = JSON.parse(fs.readFileSync(path.join(pluginDir, "i18n/id.json"), "utf8"));

const usedKeys = new Set();
for (const m of qml.matchAll(/strings\.t\(\s*"([^"]+)"\s*\)/g)) {
  usedKeys.add(m[1]);
}
for (const key of ["silent", "cool", "studio", "max"]) usedKeys.add(`preset.${key}`);
for (const key of ["cool", "quiet", "manual", "custom"]) usedKeys.add(`fan.mode.${key}`);

assert.ok(usedKeys.size > 15);
for (const k of usedKeys) {
  assert.equal(typeof en[k], "string", `missing en.json key: ${k}`);
  assert.ok(en[k].length > 0, `empty en.json key: ${k}`);
  assert.equal(typeof id[k], "string", `missing id.json key: ${k}`);
  assert.ok(id[k].length > 0, `empty id.json key: ${k}`);
}

assert.equal(/\bText\s*\{/.test(qml.replace(/component\s+PlainText:\s*Text\s*\{\s*textFormat:\s*Text\.PlainText\s*\}/, "")), false);

console.log(`PASS test_logic.mjs (${usedKeys.size} i18n keys verified)`);
