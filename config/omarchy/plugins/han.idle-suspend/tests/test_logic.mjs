import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const Logic = require("../IdleSuspendLogic.js");

// 1. Config parsing defaults and overrides
assert.deepEqual(Logic.parseConfig("", "han.idle-suspend"), {
  enabled: true,
  batteryTimeoutSeconds: 1200,
  acTimeoutSeconds: 0,
});

assert.deepEqual(Logic.parseConfig("{bad json", "han.idle-suspend"), {
  enabled: true,
  batteryTimeoutSeconds: 1200,
  acTimeoutSeconds: 0,
});

const customShell = JSON.stringify({
  plugins: [
    {
      id: "han.idle-suspend",
      enabled: true,
      batteryTimeoutSeconds: 900,
      acTimeoutSeconds: 1800,
    },
  ],
});
const customCfg = Logic.parseConfig(customShell, "han.idle-suspend");
assert.deepEqual(customCfg, {
  enabled: true,
  batteryTimeoutSeconds: 900,
  acTimeoutSeconds: 1800,
});
assert.equal(Logic.activeTimeoutSeconds(customCfg, true), 900);
assert.equal(Logic.activeTimeoutSeconds(customCfg, false), 1800);

const disabledCfg = Logic.parseConfig(
  JSON.stringify({ plugins: [{ id: "han.idle-suspend", enabled: false, batteryTimeoutSeconds: 900 }] }),
  "han.idle-suspend"
);
assert.equal(Logic.activeTimeoutSeconds(disabledCfg, true), 0);

// 2. Preflight parsing
assert.deepEqual(Logic.parsePreflightOutput("STAY_AWAKE\n"), {
  stayAwake: true,
  suspendDisabled: false,
  appInhibitorsCount: 0,
});
assert.deepEqual(Logic.parsePreflightOutput("SUSPEND_DISABLED\n"), {
  stayAwake: false,
  suspendDisabled: true,
  appInhibitorsCount: 0,
});
assert.deepEqual(
  Logic.parsePreflightOutput(JSON.stringify({ stayAwake: false, appInhibitors: [{ app: "Chrome" }] })),
  {
    stayAwake: false,
    suspendDisabled: false,
    appInhibitorsCount: 1,
  }
);

// 3. Suspend gate checks
const baseState = {
  enabled: true,
  timeoutSeconds: 1200,
  isIdle: true,
  suspending: false,
  stayAwake: false,
  suspendDisabled: false,
  appInhibitorsCount: 0,
  lastSuspendAtMs: 0,
  nowMs: 1_000_000,
};
assert.deepEqual(Logic.canAttemptSuspend(baseState), { ok: true, reason: "ready" });
assert.deepEqual(Logic.canAttemptSuspend({ ...baseState, stayAwake: true }), { ok: false, reason: "stay-awake" });
assert.deepEqual(Logic.canAttemptSuspend({ ...baseState, suspendDisabled: true }), {
  ok: false,
  reason: "suspend-disabled",
});
assert.deepEqual(Logic.canAttemptSuspend({ ...baseState, appInhibitorsCount: 2 }), {
  ok: false,
  reason: "app-inhibited",
});
assert.deepEqual(Logic.canAttemptSuspend({ ...baseState, lastSuspendAtMs: 970_000 }), {
  ok: false,
  reason: "cooldown",
});
assert.deepEqual(Logic.canAttemptSuspend({ ...baseState, lastSuspendAtMs: 900_000 }), {
  ok: true,
  reason: "ready",
});

console.log("han.idle-suspend Logic tests passed!");
