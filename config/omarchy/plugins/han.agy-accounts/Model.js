.pragma library

var MAX_ACCOUNTS = 50;

// Neutralize markup characters so dynamic text passed into Omarchy-owned
// AutoText sinks (e.g. WidgetButton.tooltipText, PanelActionButton.tooltipText)
// cannot be interpreted as HTML/rich text.
function neutralizeMarkup(value) {
  var text = String(value === undefined || value === null ? "" : value);
  text = text.replace(/[\x00-\x1f\x7f]/g, " ");
  text = text.replace(/</g, "\u2039").replace(/>/g, "\u203a");
  return text.replace(/\s+/g, " ").trim();
}

function shortenLabel(value, maxLen) {
  var limit = Math.max(4, Number(maxLen) || 14);
  var text = String(value || "").trim();
  if (text.length <= limit) return text;
  return text.slice(0, limit - 1) + "\u2026";
}

function clampPct(value) {
  if (value === null || value === undefined || typeof value === "boolean") return null;
  var num = Number(value);
  if (!isFinite(num)) return null;
  return Math.max(0, Math.min(100, Math.round(num)));
}

function normalizePayload(rawText) {
  var parsed;
  try {
    parsed = JSON.parse(String(rawText || "{}"));
  } catch (e) {
    return {
      ok: false,
      error: "invalid_json",
      keyringAvailable: true,
      activeEmail: "",
      runningSessionCount: 0,
      pendingRestart: false,
      accounts: []
    };
  }
  if (!parsed || typeof parsed !== "object") {
    return {
      ok: false,
      error: "invalid_payload",
      keyringAvailable: true,
      activeEmail: "",
      runningSessionCount: 0,
      pendingRestart: false,
      accounts: []
    };
  }
  var list = Array.isArray(parsed.accounts) ? parsed.accounts : [];
  var accounts = [];
  var count = Math.min(list.length, MAX_ACCOUNTS);
  for (var i = 0; i < count; i++) {
    var item = list[i];
    if (!item || typeof item !== "object") continue;
    var email = String(item.email || "").trim().slice(0, 254);
    if (!email) continue;
    var label = String(item.label || "").trim().slice(0, 40) || email.split("@")[0].slice(0, 24);
    accounts.push({
      email: email,
      label: label,
      tier: String(item.tier || "").trim().slice(0, 24),
      active: item.active === true,
      addedAtMs: Number(item.addedAtMs) || 0,
      lastUsedAtMs: Number(item.lastUsedAtMs) || 0,
      fiveHourRemaining: clampPct(item.fiveHourRemaining),
      fiveHourResetsAt: String(item.fiveHourResetsAt || "").slice(0, 64),
      weeklyRemaining: clampPct(item.weeklyRemaining),
      weeklyResetsAt: String(item.weeklyResetsAt || "").slice(0, 64),
      quotaFetchedAtMs: Number(item.quotaFetchedAtMs) || 0
    });
  }
  return {
    ok: parsed.ok !== false,
    error: String(parsed.error || ""),
    keyringAvailable: parsed.keyringAvailable !== false,
    activeEmail: String(parsed.activeEmail || "").trim().slice(0, 254),
    runningSessionCount: Math.max(0, Math.min(99, Number(parsed.runningSessionCount) || 0)),
    pendingRestart: parsed.pendingRestart === true,
    accounts: accounts
  };
}

function minQuotaPct(account) {
  if (!account) return null;
  var values = [];
  if (account.fiveHourRemaining !== null && account.fiveHourRemaining !== undefined)
    values.push(account.fiveHourRemaining);
  if (account.weeklyRemaining !== null && account.weeklyRemaining !== undefined)
    values.push(account.weeklyRemaining);
  if (values.length === 0) return null;
  return Math.min.apply(null, values);
}

function formatQuotaLine(account, tFn, fmtNumFn) {
  if (!account) return "";
  var parts = [];
  if (account.fiveHourRemaining !== null && account.fiveHourRemaining !== undefined) {
    parts.push(tFn("panel.quotaFiveHour").arg(fmtNumFn(account.fiveHourRemaining)));
  }
  if (account.weeklyRemaining !== null && account.weeklyRemaining !== undefined) {
    parts.push(tFn("panel.quotaWeekly").arg(fmtNumFn(account.weeklyRemaining)));
  }
  return parts.join(tFn("panel.quotaSeparator"));
}
