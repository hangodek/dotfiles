import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const pluginDir = path.resolve(import.meta.dirname, "..");
const rawJs = fs.readFileSync(path.join(pluginDir, "BreakLogic.js"), "utf8").replace(/^\.pragma\s+library\s*/m, "");

const ctx = { Math, Number, String, Array, Date, isFinite };
vm.createContext(ctx);
vm.runInContext(rawJs, ctx);

// 1. Verify defaults (20m/25s micro + 50m/10m long + 2m/10m tiered smart idle reset)
const cfg = ctx.normalizeConfig({});
assert.equal(cfg.microIntervalSec, 20 * 60);
assert.equal(cfg.microDurationSec, 25);
assert.equal(cfg.longIntervalSec, 50 * 60);
assert.equal(cfg.longDurationSec, 600);
assert.equal(cfg.idleResetSec, 120);
assert.equal(cfg.longResetSec, 600);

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

// 4. Smart tiered idle/sleep/lid resets + pause on brief away/lid closure
// Brief away/idle (90s < 2m) pauses work counters without advancing or wiping them
const briefGap = ctx.stepState({ microElapsedSec: 900, longElapsedSec: 2400 }, t0 + 90000, 90, {}, {});
assert.equal(briefGap.idleReset, false);
assert.equal(briefGap.state.microElapsedSec, 900);
assert.equal(briefGap.state.longElapsedSec, 2400);

// Two-stage shop scenario: paused at 30s (awaySinceMs = t0), returning at 90s adds zero phantom work step
const whileIdle = ctx.stepState(
  { microElapsedSec: 900, longElapsedSec: 2400 },
  t0 + 30000,
  5,
  { userIdle: true, awaySinceMs: t0, nearestPrayerSec: 3600 },
  {}
);
assert.equal(whileIdle.idleReset, false);
assert.equal(whileIdle.state.microElapsedSec, 900);
assert.equal(whileIdle.state.longElapsedSec, 2400);
assert.equal(whileIdle.state.awaySinceMs, t0);

const returnedBeforeReset = ctx.stepState(
  whileIdle.state,
  t0 + 90000,
  10,
  { userIdle: false, nearestPrayerSec: 3600 },
  {}
);
assert.equal(returnedBeforeReset.idleReset, false);
assert.equal(returnedBeforeReset.state.awaySinceMs, 0);
assert.equal(returnedBeforeReset.state.microElapsedSec, 900);
assert.equal(returnedBeforeReset.state.longElapsedSec, 2400);

// Returning at >= 2m resets micro eye break while keeping long break progress
const returnedAfterMicroReset = ctx.stepState(
  whileIdle.state,
  t0 + 125000,
  10,
  { userIdle: false, nearestPrayerSec: 3600 },
  {}
);
assert.equal(returnedAfterMicroReset.idleReset, true);
assert.equal(returnedAfterMicroReset.state.awaySinceMs, 0);
assert.equal(returnedAfterMicroReset.state.microElapsedSec, 0);
assert.equal(returnedAfterMicroReset.state.longElapsedSec, 2400);

// Medium sleep/away (6m >= 2m, < 10m) resets eye break (micro) while keeping long progress
const medGap = ctx.stepState({ microElapsedSec: 900, longElapsedSec: 2400 }, t0 + 360000, 360, {}, {});
assert.equal(medGap.idleReset, true);
assert.equal(medGap.state.microElapsedSec, 0);
assert.equal(medGap.state.longElapsedSec, 2400);

// Long sleep/away (>= 10m) resets BOTH micro & long timers
const afterSleepGap = ctx.stepState({ microElapsedSec: 900, longElapsedSec: 2400 }, t0 + 620000, 620, {}, {});
assert.equal(afterSleepGap.idleReset, true);
assert.equal(afterSleepGap.state.microElapsedSec, 0);
assert.equal(afterSleepGap.state.longElapsedSec, 0);

// Held screen lock >= 10m resets both
const afterLockHold = ctx.stepState({ microElapsedSec: 800, longElapsedSec: 2000 }, t0 + 5000, 5, { sysLocked: true, lockHeldSec: 610 }, {});
assert.equal(afterLockHold.idleReset, true);
assert.equal(afterLockHold.state.longElapsedSec, 0);

// Active break completes naturally via wall-clock while laptop slept / lid closed
const breakDoneOverSleep = ctx.stepState(longHit.state, t0 + 650000, 650, { sleeping: false }, {});
assert.equal(breakDoneOverSleep.finishedBreak, "long");
assert.equal(breakDoneOverSleep.state.activeBreak, null);
assert.equal(breakDoneOverSleep.state.microElapsedSec, 0);
assert.equal(breakDoneOverSleep.state.longElapsedSec, 0);

// Persisted state: fast shell reload (<15s) keeps exact progress; offline suspend (>=10m) resets cleanly
const fastReload = ctx.reconcilePersistedState({ savedAtMs: t0, microElapsedSec: 900, longElapsedSec: 2400 }, t0 + 4000, {});
assert.equal(fastReload.state.microElapsedSec, 900);
assert.equal(fastReload.state.longElapsedSec, 2400);
const coldAfterSleep = ctx.reconcilePersistedState({ savedAtMs: t0, microElapsedSec: 900, longElapsedSec: 2400 }, t0 + 650000, {});
assert.equal(coldAfterSleep.state.microElapsedSec, 0);
assert.equal(coldAfterSleep.state.longElapsedSec, 0);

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
assert.ok(overlaySrc.includes("forceActiveFocus"));
const barSrc = fs.readFileSync(path.join(pluginDir, "BarWidget.qml"), "utf8");
assert.ok(barSrc.includes("PrepareForSleep"));
assert.ok(barSrc.includes("LidClosed"));
assert.ok(barSrc.includes("idlePauseSeconds"));
assert.ok(barSrc.includes("idleMonitorRearmTimer"));

console.log("ALL BREAK LOGIC TESTS PASSED");
