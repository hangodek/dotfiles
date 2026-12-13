var DEFAULT_BATTERY_TIMEOUT_SECONDS = 1200;
var DEFAULT_AC_TIMEOUT_SECONDS = 0;
var SUSPEND_COOLDOWN_MS = 60000;

function nonNegativeInt(value, fallback) {
  var n = Number(value);
  if (!isFinite(n) || n < 0) return fallback;
  return Math.floor(n);
}

function parseConfig(shellJsonText, pluginId) {
  var targetId = pluginId || "han.idle-suspend";
  var defaults = {
    enabled: true,
    batteryTimeoutSeconds: DEFAULT_BATTERY_TIMEOUT_SECONDS,
    acTimeoutSeconds: DEFAULT_AC_TIMEOUT_SECONDS
  };

  if (!shellJsonText || typeof shellJsonText !== "string") return defaults;

  var parsed;
  try {
    parsed = JSON.parse(shellJsonText);
  } catch (e) {
    return defaults;
  }

  var plugins = parsed && Array.isArray(parsed.plugins) ? parsed.plugins : [];
  for (var i = 0; i < plugins.length; i++) {
    var entry = plugins[i];
    if (!entry || entry.id !== targetId) continue;
    return {
      enabled: entry.enabled !== false,
      batteryTimeoutSeconds: nonNegativeInt(entry.batteryTimeoutSeconds, DEFAULT_BATTERY_TIMEOUT_SECONDS),
      acTimeoutSeconds: nonNegativeInt(entry.acTimeoutSeconds, DEFAULT_AC_TIMEOUT_SECONDS)
    };
  }
  return defaults;
}

function activeTimeoutSeconds(config, onBattery) {
  if (!config || !config.enabled) return 0;
  return onBattery ? config.batteryTimeoutSeconds : config.acTimeoutSeconds;
}

function parsePreflightOutput(raw) {
  var text = String(raw || "").trim();
  if (text === "STAY_AWAKE") {
    return { stayAwake: true, suspendDisabled: false, appInhibitorsCount: 0 };
  }
  if (text === "SUSPEND_DISABLED") {
    return { stayAwake: false, suspendDisabled: true, appInhibitorsCount: 0 };
  }
  if (!text) {
    return { stayAwake: false, suspendDisabled: false, appInhibitorsCount: 0 };
  }
  try {
    var parsed = JSON.parse(text);
    return {
      stayAwake: Boolean(parsed && parsed.stayAwake),
      suspendDisabled: false,
      appInhibitorsCount: parsed && Array.isArray(parsed.appInhibitors) ? parsed.appInhibitors.length : 0
    };
  } catch (e) {
    return { stayAwake: false, suspendDisabled: false, appInhibitorsCount: 0 };
  }
}

function canAttemptSuspend(state) {
  if (!state || !state.enabled) return { ok: false, reason: "disabled" };
  if (!(state.timeoutSeconds > 0)) return { ok: false, reason: "timeout-disabled" };
  if (!state.isIdle) return { ok: false, reason: "not-idle" };
  if (state.suspending) return { ok: false, reason: "already-suspending" };
  if (state.stayAwake) return { ok: false, reason: "stay-awake" };
  if (state.suspendDisabled) return { ok: false, reason: "suspend-disabled" };
  if ((state.appInhibitorsCount || 0) > 0) return { ok: false, reason: "app-inhibited" };
  if (state.lastSuspendAtMs > 0 && (state.nowMs - state.lastSuspendAtMs) < SUSPEND_COOLDOWN_MS) {
    return { ok: false, reason: "cooldown" };
  }
  return { ok: true, reason: "ready" };
}

if (typeof module !== "undefined") {
  module.exports = {
    DEFAULT_BATTERY_TIMEOUT_SECONDS: DEFAULT_BATTERY_TIMEOUT_SECONDS,
    DEFAULT_AC_TIMEOUT_SECONDS: DEFAULT_AC_TIMEOUT_SECONDS,
    SUSPEND_COOLDOWN_MS: SUSPEND_COOLDOWN_MS,
    nonNegativeInt: nonNegativeInt,
    parseConfig: parseConfig,
    activeTimeoutSeconds: activeTimeoutSeconds,
    parsePreflightOutput: parsePreflightOutput,
    canAttemptSuspend: canAttemptSuspend
  };
}
