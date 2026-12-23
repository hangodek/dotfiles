.pragma library

var PRESETS = {
  silent: { id: "silent", systemProfile: "power-saver", ecMode: "eco", fanMode: "custom", pl1W: 10, pl2W: 35 },
  cool: { id: "cool", systemProfile: "balanced", ecMode: "eco", fanMode: "custom", pl1W: 15, pl2W: 35 },
  studio: { id: "studio", systemProfile: "performance", ecMode: "perf", fanMode: "custom", pl1W: 22, pl2W: 45 },
  max: { id: "max", systemProfile: "performance", ecMode: "perf", fanMode: "custom", pl1W: 28, pl2W: 60 }
}

var PRESET_ORDER = ["silent", "cool", "studio", "max"]
var SYSTEM_PROFILES = ["power-saver", "balanced", "performance"]
var EC_MODES = ["eco", "perf"]
var FAN_MODES = ["cool", "quiet", "manual", "custom"]

// 4-point curve: silent 0% up to 55C, then jumps straight past the ~25% ACPI spin floor at 56C.
var DEFAULT_CURVE = [
  { temp: 55, speed: 0 },
  { temp: 56, speed: 30 },
  { temp: 68, speed: 60 },
  { temp: 75, speed: 100 }
]

// Once spinning, the fan only stops this far below the curve's off point, and only after a minimum
// run time, so load hovering around the off point cannot cycle it on and off.
var FAN_STOP_MARGIN_C = 5
var FAN_MIN_RUN_MS = 60000
var TEMP_SMOOTHING = 0.3
var TEMP_SMOOTHING_BYPASS_C = 70

// RAPL limits for a plain system profile (no preset). Keep in sync with system/usr/local/bin/han-power-tuning.
var PROFILE_LIMITS = {
  "power-saver": { pl1W: 10, pl2W: 35 },
  "balanced": { pl1W: 15, pl2W: 35 }
}

var DEFAULT_BOUNDS = {
  minPl1W: 7,
  maxPl1W: 28,
  minPl2W: 35,
  maxPl2W: 60
}

function finiteNumber(value, fallback) {
  var number = Number(value)
  return isFinite(number) ? number : fallback
}

function clamp(value, minimum, maximum) {
  return Math.max(minimum, Math.min(maximum, value))
}

function neutralizeMarkup(value) {
  return String(value === undefined || value === null ? "" : value)
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .replace(/</g, "\u2039")
    .replace(/>/g, "\u203a")
}

function sanitizeLabel(value, maxLen) {
  var limit = maxLen || 64
  var cleaned = String(value === undefined || value === null ? "" : value)
    .replace(/[\r\n\t\u0000-\u001f\u007f]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  if (cleaned.length > limit) return cleaned.slice(0, Math.max(0, limit - 1)) + "…"
  return cleaned
}

function cloneDefaultCurve() {
  var out = []
  for (var i = 0; i < DEFAULT_CURVE.length; i++) {
    out.push({ temp: DEFAULT_CURVE[i].temp, speed: DEFAULT_CURVE[i].speed })
  }
  return out
}

function parseDiscovery(raw) {
  var out = {
    cpuTempPath: "",
    coolingCurPath: "",
    coolingMaxPath: "",
    coolingAuxCurPath: "",
    coolingAuxMaxPath: "",
    raplPl1Path: "",
    raplPl2Path: "",
    raplMaxPl1Path: "",
    raplMaxPl2Path: "",
    raplMinPl1Path: "",
    raplMinPl2Path: "",
    acOnlinePath: "",
    batStatusPath: "",
    hasPanafan: false,
    hasRootHelper: false
  }
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].replace(/\r$/, "")
    if (!line) continue
    var tabIdx = line.indexOf("\t")
    if (tabIdx <= 0) continue
    var key = line.slice(0, tabIdx).trim()
    var val = sanitizeLabel(line.slice(tabIdx + 1), 256)
    if (key === "cpu_temp") out.cpuTempPath = val
    else if (key === "cooling_cur") out.coolingCurPath = val
    else if (key === "cooling_max") out.coolingMaxPath = val
    else if (key === "cooling_aux_cur") out.coolingAuxCurPath = val
    else if (key === "cooling_aux_max") out.coolingAuxMaxPath = val
    else if (key === "rapl_pl1") out.raplPl1Path = val
    else if (key === "rapl_pl2") out.raplPl2Path = val
    else if (key === "dptf_pl1_max") out.raplMaxPl1Path = val
    else if (key === "dptf_pl2_max") out.raplMaxPl2Path = val
    else if (key === "dptf_pl1_min") out.raplMinPl1Path = val
    else if (key === "dptf_pl2_min") out.raplMinPl2Path = val
    else if (key === "ac_online") out.acOnlinePath = val
    else if (key === "bat_status") out.batStatusPath = val
    else if (key === "has_panafan") out.hasPanafan = val === "1"
    else if (key === "has_root_helper") out.hasRootHelper = val === "1"
  }
  return out
}

function parsePanafanStatus(raw) {
  var out = { mode: "", fan: "", systemProfile: "" }
  var text = String(raw || "").trim()
  if (!text || text.length > 16384) return out

  if (text.charAt(0) === "{") {
    try {
      var parsed = JSON.parse(text)
      if (parsed && typeof parsed === "object" && parsed.ok === true && parsed.value && typeof parsed.value === "object") {
        out.mode = sanitizeLabel(parsed.value.mode || "", 24).toLowerCase()
        out.fan = sanitizeLabel(parsed.value.fan || "", 32).toLowerCase()
        out.systemProfile = sanitizeLabel(parsed.value.system_power_profile || "", 24).toLowerCase()
        return out
      }
    } catch (e) {
      return out
    }
  }

  var lines = text.split("\n")
  for (var i = 0; i < lines.length; i++) {
    var colon = lines[i].indexOf(":")
    if (colon <= 0) continue
    var k = lines[i].slice(0, colon).trim().toLowerCase()
    var v = sanitizeLabel(lines[i].slice(colon + 1), 32).toLowerCase()
    if (k === "mode") out.mode = v
    else if (k === "fan") out.fan = v
    else if (k === "system_power_profile") out.systemProfile = v
  }
  return out
}

function clampRaplLimits(pl1W, pl2W, bounds) {
  var b = bounds || {}
  var min1 = Math.max(1, Math.round(finiteNumber(b.minPl1W, DEFAULT_BOUNDS.minPl1W)))
  var max1 = Math.max(min1, Math.round(finiteNumber(b.maxPl1W, DEFAULT_BOUNDS.maxPl1W)))
  var min2 = Math.max(1, Math.round(finiteNumber(b.minPl2W, DEFAULT_BOUNDS.minPl2W)))
  var max2 = Math.max(min2, Math.round(finiteNumber(b.maxPl2W, DEFAULT_BOUNDS.maxPl2W)))

  var c1 = clamp(Math.round(finiteNumber(pl1W, 15)), min1, max1)
  var low2 = Math.max(c1, min2)
  var high2 = Math.max(low2, max2)
  var c2 = clamp(Math.round(finiteNumber(pl2W, 35)), low2, high2)
  return { pl1W: c1, pl2W: c2 }
}

// Performance (and anything unknown) gets the hardware maximum.
function limitsForProfile(profile, bounds) {
  var b = bounds || DEFAULT_BOUNDS
  var limits = PROFILE_LIMITS[String(profile || "").trim().toLowerCase()]
  return limits
    ? clampRaplLimits(limits.pl1W, limits.pl2W, b)
    : clampRaplLimits(finiteNumber(b.maxPl1W, DEFAULT_BOUNDS.maxPl1W), finiteNumber(b.maxPl2W, DEFAULT_BOUNDS.maxPl2W), b)
}

// Short coretemp spikes are averaged out. Rising into the hot range is followed immediately;
// cooling back down is always smoothed so bursty load does not make the fan surge.
function smoothTemperature(previousC, rawC) {
  var raw = finiteNumber(rawC, -1)
  var prev = finiteNumber(previousC, -1)
  if (raw < 0) return -1
  if (prev < 0 || (raw >= TEMP_SMOOTHING_BYPASS_C && raw > prev)) return raw
  return prev + TEMP_SMOOTHING * (raw - prev)
}

// Hardware TFN1._FIF uses 2% steps across cooling_device max_state=50.
function snapFanSpeed(pct) {
  var n = finiteNumber(pct, 0)
  var snapped = Math.round(n / 2) * 2
  return clamp(snapped, 0, 100)
}

function normalizeCurvePoints(points) {
  var src = Array.isArray(points) ? points : []
  var out = []
  var count = DEFAULT_CURVE.length
  for (var i = 0; i < count; i++) {
    var pt = src[i] && typeof src[i] === "object" ? src[i] : DEFAULT_CURVE[i]
    var minAllowed = i === 0 ? 35 : out[i - 1].temp + 1
    var maxAllowed = 95 - (count - 1 - i)
    var rawTemp = Math.round(finiteNumber(pt.temp, DEFAULT_CURVE[i].temp))
    var temp = clamp(rawTemp, minAllowed, maxAllowed)
    var speed = snapFanSpeed(finiteNumber(pt.speed, DEFAULT_CURVE[i].speed))
    out.push({ temp: temp, speed: speed })
  }
  return out
}

// runningMs: how long the fan has been spinning; omit it to skip the minimum run time.
function evaluateFanCurve(tempC, points, currentPct, lastPeakTempC, hysteresisC, runningMs) {
  var pts = normalizeCurvePoints(points)
  var hyst = clamp(Math.round(finiteNumber(hysteresisC, 3)), 1, 8)
  // Whole degrees, so a fractional smoothed value cannot land between the 0% and spin-up points.
  var t = Math.round(finiteNumber(tempC, -1))
  var curValid = currentPct !== undefined && currentPct !== null && isFinite(Number(currentPct)) && Number(currentPct) >= 0
  var cur = curValid ? snapFanSpeed(currentPct) : -1
  var prevPeak = finiteNumber(lastPeakTempC, -1)

  if (t < 0) {
    return {
      speedPct: curValid ? cur : pts[0].speed,
      nextPeakTempC: prevPeak,
      changed: false
    }
  }

  var rawTarget = pts[0].speed
  if (t <= pts[0].temp) {
    rawTarget = pts[0].speed
  } else if (t >= pts[pts.length - 1].temp) {
    rawTarget = pts[pts.length - 1].speed
  } else {
    for (var i = 0; i < pts.length - 1; i++) {
      var p0 = pts[i]
      var p1 = pts[i + 1]
      if (t >= p0.temp && t <= p1.temp) {
        var span = Math.max(1, p1.temp - p0.temp)
        var frac = (t - p0.temp) / span
        rawTarget = snapFanSpeed(p0.speed + frac * (p1.speed - p0.speed))
        break
      }
    }
  }

  if (!curValid) {
    return { speedPct: rawTarget, nextPeakTempC: t, changed: true }
  }
  if (cur > 0 && rawTarget === 0) {
    var offTemp = pts[0].temp
    var floorPct = 0
    for (var z = 0; z < pts.length; z++) {
      if (pts[z].speed > 0) {
        floorPct = pts[z].speed
        break
      }
      offTemp = pts[z].temp
    }
    if (t <= offTemp - FAN_STOP_MARGIN_C && finiteNumber(runningMs, FAN_MIN_RUN_MS) >= FAN_MIN_RUN_MS) {
      return { speedPct: 0, nextPeakTempC: t, changed: true }
    }
    rawTarget = Math.min(cur, floorPct)
  }
  if (rawTarget > cur) {
    return { speedPct: rawTarget, nextPeakTempC: t, changed: true }
  }
  if (rawTarget === cur) {
    return { speedPct: cur, nextPeakTempC: prevPeak >= 0 ? Math.max(prevPeak, t) : t, changed: false }
  }

  var peak = prevPeak >= 0 ? prevPeak : t
  if (t <= peak - hyst) {
    return { speedPct: rawTarget, nextPeakTempC: t, changed: true }
  }
  return { speedPct: cur, nextPeakTempC: Math.max(peak, t), changed: false }
}

function parseSavedState(rawJson) {
  var defaults = {
    valid: false,
    activePreset: "",
    fanMode: "cool",
    manualFanPct: 50,
    pl1W: 15,
    pl2W: 35,
    curvePoints: cloneDefaultCurve()
  }
  var text = String(rawJson || "").trim()
  if (!text || text.length > 16384) return defaults
  try {
    var parsed = JSON.parse(text)
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return defaults
    var preset = sanitizeLabel(parsed.activePreset || "", 16).toLowerCase()
    if (!PRESETS[preset]) preset = ""
    var fanMode = sanitizeLabel(parsed.fanMode || "", 16).toLowerCase()
    if (FAN_MODES.indexOf(fanMode) === -1) fanMode = defaults.fanMode
    if (preset && PRESETS[preset].fanMode !== fanMode) preset = ""
    var manualFanPct = snapFanSpeed(finiteNumber(parsed.manualFanPct, defaults.manualFanPct))
    var limits = clampRaplLimits(parsed.pl1W, parsed.pl2W, DEFAULT_BOUNDS)
    var curvePoints = normalizeCurvePoints(parsed.curvePoints)
    return {
      valid: true,
      activePreset: preset,
      fanMode: fanMode,
      manualFanPct: manualFanPct,
      pl1W: limits.pl1W,
      pl2W: limits.pl2W,
      curvePoints: curvePoints
    }
  } catch (e) {
    return defaults
  }
}

function serializeState(stateObj) {
  var s = stateObj && typeof stateObj === "object" ? stateObj : {}
  var preset = sanitizeLabel(s.activePreset || "", 16).toLowerCase()
  if (!PRESETS[preset]) preset = ""
  var fanMode = sanitizeLabel(s.fanMode || "", 16).toLowerCase()
  if (FAN_MODES.indexOf(fanMode) === -1) fanMode = "cool"
  var limits = clampRaplLimits(s.pl1W, s.pl2W, DEFAULT_BOUNDS)
  var clean = {
    activePreset: preset,
    fanMode: fanMode,
    manualFanPct: snapFanSpeed(finiteNumber(s.manualFanPct, 50)),
    pl1W: limits.pl1W,
    pl2W: limits.pl2W,
    curvePoints: normalizeCurvePoints(s.curvePoints)
  }
  return JSON.stringify(clean, null, 2) + "\n"
}

function autoFanModeForProfile(systemProfile, ecMode) {
  var p = String(systemProfile || "").trim().toLowerCase()
  if (p === "performance") return "cool"
  if (p === "balanced" || p === "power-saver") return "quiet"
  var m = String(ecMode || "").trim().toLowerCase()
  if (m === "perf") return "cool"
  if (m === "eco") return "quiet"
  return ""
}

function resolvePanafanFanMode(fanStr, ecMode, systemProfile) {
  var f = sanitizeLabel(fanStr, 32).toLowerCase()
  if (f === "auto:quiet") return { mode: "quiet", ecFanProfile: "quiet", manualPct: -1 }
  if (f === "auto:cool") return { mode: "cool", ecFanProfile: "cool", manualPct: -1 }
  if (f === "auto") {
    var autoMode = autoFanModeForProfile(systemProfile, ecMode)
    return { mode: autoMode, ecFanProfile: autoMode, manualPct: -1 }
  }
  if (f.indexOf("override:") === 0) {
    var rawOv = f.slice(9).trim()
    if (/^\d+$/.test(rawOv)) {
      var ov = parseInt(rawOv, 10)
      if (ov === 0) {
        var fallback = autoFanModeForProfile(systemProfile, ecMode)
        return { mode: fallback, ecFanProfile: fallback, manualPct: -1 }
      }
      return { mode: "manual", ecFanProfile: "", manualPct: snapFanSpeed(ov) }
    }
  }
  return { mode: "", ecFanProfile: "", manualPct: -1 }
}

function shouldReleaseFanOverride(currentFanMode, prevProfile, nextProfile, suppressedProfile) {
  var mode = String(currentFanMode || "").trim().toLowerCase()
  var prev = String(prevProfile || "").trim().toLowerCase()
  var next = String(nextProfile || "").trim().toLowerCase()
  var suppressed = String(suppressedProfile || "").trim().toLowerCase()
  if (mode !== "custom" && mode !== "manual") return false
  if (SYSTEM_PROFILES.indexOf(next) === -1) return false
  if (prev === "" || prev === next) return false
  if (next === suppressed) return false
  return true
}

function shouldEnsureQuietForZero(targetPct, ecFanProfile, forceApply) {
  return snapFanSpeed(targetPct) === 0 && (forceApply === true || String(ecFanProfile || "").trim().toLowerCase() !== "quiet")
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    PRESETS: PRESETS,
    PRESET_ORDER: PRESET_ORDER,
    SYSTEM_PROFILES: SYSTEM_PROFILES,
    EC_MODES: EC_MODES,
    FAN_MODES: FAN_MODES,
    DEFAULT_CURVE: DEFAULT_CURVE,
    DEFAULT_BOUNDS: DEFAULT_BOUNDS,
    PROFILE_LIMITS: PROFILE_LIMITS,
    limitsForProfile: limitsForProfile,
    smoothTemperature: smoothTemperature,
    finiteNumber: finiteNumber,
    clamp: clamp,
    neutralizeMarkup: neutralizeMarkup,
    sanitizeLabel: sanitizeLabel,
    cloneDefaultCurve: cloneDefaultCurve,
    parseDiscovery: parseDiscovery,
    parsePanafanStatus: parsePanafanStatus,
    clampRaplLimits: clampRaplLimits,
    snapFanSpeed: snapFanSpeed,
    normalizeCurvePoints: normalizeCurvePoints,
    evaluateFanCurve: evaluateFanCurve,
    parseSavedState: parseSavedState,
    serializeState: serializeState,
    autoFanModeForProfile: autoFanModeForProfile,
    resolvePanafanFanMode: resolvePanafanFanMode,
    shouldReleaseFanOverride: shouldReleaseFanOverride,
    shouldEnsureQuietForZero: shouldEnsureQuietForZero
  }
}
