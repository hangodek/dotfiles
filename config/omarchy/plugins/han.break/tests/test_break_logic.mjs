import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const pluginDir = path.resolve(import.meta.dirname, "..");
const rawJs = fs.readFileSync(path.join(pluginDir, "BreakLogic.js"), "utf8").replace(/^\.pragma\s+library\s*/m, "");

const ctx = { Math, Number, String, Array, Date, isFinite };
vm.createContext(ctx);
vm.runInContext(rawJs, ctx);

// 1. Verify Opsi A research-optimal defaults (20m/25s micro + 50m/10m long + 3m idle reset)
const cfg = ctx.normalizeConfig({});
assert.equal(cfg.microIntervalSec, 20 * 60);
assert.equal(cfg.microDurationSec, 25);
assert.equal(cfg.longIntervalSec, 50 * 60);
assert.equal(cfg.longDurationSec, 600);
assert.equal(cfg.idleResetSec, 180);

// 2. Micro-break triggers cleanly at 20m and resets microElapsedSec without zeroing longElapsedSec
let state = { microElapsedSec: 1195, longElapsedSec: 1195, activeBreak: null, pausedUntilMs: 0 };
const t0 = 1_000_000;
const microHit = ctx.stepState(state, t0, 5, { userIdle: false, prayerLockActive: false, nearestPrayerSec: 3600 }, {});
assert.equal(microHit.triggeredBreak, "micro");
assert.equal(microHit.breakRemainingSec, 25);
assert.ok(microHit.state.activeBreak);
assert.equal(microHit.state.activeBreak.type, "micro");

// While micro break is running, finishing at endsAtMs resets micro to 0 and keeps long progress
const afterMicro = ctx.stepState(microHit.state, t0 + 25000, 1, {}, {});
assert.equal(afterMicro.finishedBreak, "micro");
assert.equal(afterMicro.state.activeBreak, null);
assert.equal(afterMicro.state.microElapsedSec, 0);
assert.equal(afterMicro.state.longElapsedSec, 1200);

// 3. Long break avoids colliding right after micro break (at 48.5m, waits for 50m long break)
let almostLong = { microElapsedSec: 1198, longElapsedSec: 2940, activeBreak: null, pausedUntilMs: 0 };
const skipMicroNearLong = ctx.stepState(almostLong, t0, 5, { nearestPrayerSec: 3600 }, {});
assert.equal(skipMicroNearLong.triggeredBreak, null);

// Reaching 50m triggers long break (600s) and finishing resets BOTH timers to 0
let atLong = { microElapsedSec: 1199, longElapsedSec: 2995, activeBreak: null, pausedUntilMs: 0 };
const longHit = ctx.stepState(atLong, t0, 5, { nearestPrayerSec: 3600 }, {});
assert.equal(longHit.triggeredBreak, "long");
assert.equal(longHit.breakRemainingSec, 600);
const afterLong = ctx.stepState(longHit.state, t0 + 600000, 1, {}, {});
assert.equal(afterLong.finishedBreak, "long");
assert.equal(afterLong.state.microElapsedSec, 0);
assert.equal(afterLong.state.longElapsedSec, 0);

// 4. Smart Idle Reset on suspend/wall-clock gap or screen lock >= 3m
const afterSleepGap = ctx.stepState({ microElapsedSec: 900, longElapsedSec: 2400 }, t0 + 200000, 200, {}, {});
assert.equal(afterSleepGap.idleReset, true);
assert.equal(afterSleepGap.state.microElapsedSec, 0);
assert.equal(afterSleepGap.state.longElapsedSec, 0);

const afterLockHold = ctx.stepState({ microElapsedSec: 800, longElapsedSec: 2000 }, t0 + 5000, 5, { lockHeldSec: 185 }, {});
assert.equal(afterLockHold.idleReset, true);
assert.equal(afterLockHold.state.longElapsedSec, 0);

// 5. Defers near prayer time (<= 10 min before adzan) & yields to active prayerLock
const deferred = ctx.stepState({ microElapsedSec: 1198, longElapsedSec: 2998 }, t0, 5, { nearestPrayerSec: 500 }, {});
assert.equal(deferred.triggeredBreak, null);
assert.equal(deferred.deferredByPrayer, true);

const yieldToPrayer = ctx.stepState(longHit.state, t0 + 5000, 5, { prayerLockActive: true }, {});
assert.equal(yieldToPrayer.finishedBreak, "long");
assert.equal(yieldToPrayer.state.activeBreak, null);

// 6. Static UI safety assertions
for (const qmlFile of ["BarWidget.qml", "BreakOverlay.qml"]) {
  const src = fs.readFileSync(path.join(pluginDir, qmlFile), "utf8");
  assert.ok(!src.includes("Qt.formatDate("), `${qmlFile}: avoid Qt.formatDate(locale)`);
  assert.ok(src.includes("Text.PlainText"), `${qmlFile}: enforce Text.PlainText`);
}
const overlaySrc = fs.readFileSync(path.join(pluginDir, "BreakOverlay.qml"), "utf8");
assert.ok(overlaySrc.includes("emergencyDismissed()"));

console.log("ALL BREAK LOGIC TESTS PASSED");
