import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "PowerLogic.js" as Logic

Panel {
  id: root

  moduleName: "han.power-control"
  ipcTarget: "han.power-control"
  manageIpc: false

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  readonly property color foreground: Commons.Color.popups.text
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color muted: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.72)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string pluginDir: {
    var url = String(Qt.resolvedUrl("."))
    if (url.indexOf("file://") === 0) return decodeURIComponent(url.slice(7)).replace(/\/$/, "")
    return url.replace(/\/$/, "")
  }
  readonly property string ctlBin: "/usr/local/bin/han-power-ctl"
  readonly property string stateFilePath: {
    var stateHome = Quickshell.env("XDG_STATE_HOME")
    if (!stateHome) stateHome = Quickshell.env("HOME") + "/.local/state"
    return stateHome + "/han.power-control/state.json"
  }

  readonly property string barMode: String(setting("barMode", "Compact"))
  readonly property bool iconOnly: barMode === "Icon"
  readonly property int closedRefreshMs: Math.max(2000, Math.min(30000, Math.round(Number(setting("closedRefreshSec", 3)) * 1000)))
  readonly property int openRefreshMs: Math.max(1000, Math.min(10000, Math.round(Number(setting("openRefreshSec", 2)) * 1000)))
  readonly property int hysteresisC: Math.max(1, Math.min(8, Math.round(Number(setting("hysteresisC", 3)))))

  // Optional preview hooks for headless bar rendering checks (no Celsius on bar).
  property int previewFanPct: -1
  property string previewFanMode: ""
  property string previewEcMode: ""

  // ---- Discovered sysfs paths & capabilities ----
  property string cpuTempPath: ""
  property string coolingCurPath: ""
  property string coolingMaxPath: ""
  property string coolingAuxCurPath: ""
  property string coolingAuxMaxPath: ""
  property string raplPl1Path: ""
  property string raplPl2Path: ""
  property string raplMinPl1Path: ""
  property string raplMaxPl1Path: ""
  property string raplMinPl2Path: ""
  property string raplMaxPl2Path: ""
  property string acOnlinePath: ""
  property string batStatusPath: ""
  property bool hasPanafan: false
  property bool hasRootHelper: false
  property bool discoveryDone: false

  // ---- Live hardware telemetry ----
  property real cpuTempC: -1
  property real smoothedTempC: -1
  property int coolingCurState: -1
  property int coolingMaxState: 50
  property int coolingAuxState: -1
  property int coolingAuxMaxState: 50
  property int livePl1W: 15
  property int livePl2W: 35
  property var hwBounds: ({ minPl1W: 7, maxPl1W: 28, minPl2W: 35, maxPl2W: 60 })
  property bool acOnline: true
  property string batStatus: ""
  property string systemProfile: ""
  property string ecMode: ""

  // ---- Persisted user state ----
  property bool savedStateLoaded: false
  property bool hasSavedState: false
  property string activePreset: ""
  property string fanMode: "cool"
  property int manualFanPct: 50
  property int pendingPl1W: 15
  property int pendingPl2W: 35
  property var curvePoints: Logic.cloneDefaultCurve()
  property real lastPeakTempC: -1
  property int appliedCurvePct: -1
  property int evaluatedTargetPct: 0
  property double lastFanWriteMs: 0
  property double _fanRunningSinceMs: 0
  property double _coolingSampleMs: 0
  property double _auxSampleMs: 0
  property bool _presetRestorePending: false
  property string commandError: ""
  property var _cmdQueue: []
  property string _activeCmdTag: ""
  property bool _tdpSyncedFromHw: false
  property bool _pendingCurveApply: false
  property bool _queueBusy: false
  property bool applyingTdp: false
  property bool _needsReconcile: false
  property double _lastSampleMs: 0
  property string _lastObservedProfile: ""
  property string _overrideProfile: ""
  property string _suppressAutoReleaseProfile: ""
  property string _ecFanProfile: ""
  property string _preSleepProfile: ""
  property bool _wakePendingCheck: false

  readonly property bool commandBusy: controlProc.running || _queueBusy
  readonly property bool isPreviewMode: previewFanMode !== "" || previewEcMode !== "" || previewFanPct >= 0
  readonly property string effectiveFanMode: previewFanMode !== "" ? previewFanMode : fanMode
  readonly property string effectiveEcMode: previewEcMode !== "" ? previewEcMode : ecMode
  readonly property bool showFanSection: hasPanafan || previewFanMode !== ""
  readonly property int coolingCurPct: previewFanPct >= 0
    ? Logic.snapFanSpeed(previewFanPct)
    : ((coolingCurState >= 0 && coolingMaxState > 0)
        ? Logic.snapFanSpeed(coolingCurState * 100 / coolingMaxState)
        : -1)
  readonly property int coolingAuxPct: (coolingAuxState >= 0 && coolingAuxMaxState > 0)
    ? Logic.snapFanSpeed(coolingAuxState * 100 / coolingAuxMaxState)
    : -1
  readonly property bool overrideActive: effectiveFanMode === "manual" || effectiveFanMode === "custom"
  readonly property bool tdpDirty: (pendingPl1W !== livePl1W || pendingPl2W !== livePl2W) && !commandBusy

  function formatInt(val) {
    return Commons.I18n.formatNumber(Math.round(val), 0)
  }

  function formatPercent(val) {
    return isFinite(val) && val >= 0 ? formatInt(val) + "%" : strings.t("unavailable")
  }

  function ecModeLabel(mode) {
    var m = String(mode || "").toLowerCase()
    if (m === "eco") return strings.t("ec.eco")
    if (m === "perf") return strings.t("ec.perf")
    return strings.t("unavailable")
  }

  function systemProfileLabel(prof) {
    var p = String(prof || "").toLowerCase()
    if (p === "power-saver") return strings.t("profile.power-saver")
    if (p === "balanced") return strings.t("profile.balanced")
    if (p === "performance") return strings.t("profile.performance")
    return p !== "" ? Logic.sanitizeLabel(p, 16) : strings.t("unavailable")
  }

  function liveFanPercent() {
    if (previewFanPct >= 0) return Logic.snapFanSpeed(previewFanPct)
    if (effectiveFanMode === "custom") {
      if (coolingCurPct > 0) return coolingCurPct
      return evaluatedTargetPct >= 0 ? Logic.snapFanSpeed(evaluatedTargetPct) : 0
    }
    if (effectiveFanMode === "manual") {
      if (manualFanPct === 0) return coolingCurPct >= 0 ? coolingCurPct : 0
      return coolingCurPct > 0 ? coolingCurPct : Logic.snapFanSpeed(manualFanPct)
    }
    // Firmware EC Auto (cool/quiet): TFN1 cur_state stays 0 unless externally overridden via _FSL > 0.
    return coolingCurPct > 0 ? coolingCurPct : -1
  }

  function fanBadgeText() {
    var pct = liveFanPercent()
    return pct >= 0 ? formatPercent(pct) : strings.t("fan.auto")
  }

  function barLabel() {
    if (iconOnly) return "󰈐"
    var fanPart = fanBadgeText()
    if (barButton.vertical) {
      return barMode === "Full" ? ("󰈐\n" + fanPart) : fanPart
    }
    if (barMode === "Full") {
      return "󰈐 " + fanPart + " · " + formatInt(livePl1W) + "W"
    }
    return "󰈐 " + fanPart
  }

  function tooltipText() {
    var lines = []
    if (showFanSection) {
      lines.push(Logic.neutralizeMarkup(strings.t("tooltip.fan")
        .arg(fanBadgeText())
        .arg(strings.t("fan.mode." + effectiveFanMode))))
    }
    lines.push(Logic.neutralizeMarkup(strings.t("tooltip.limits")
      .arg(systemProfileLabel(systemProfile))
      .arg(ecModeLabel(effectiveEcMode))
      .arg(formatInt(livePl1W) + "W")
      .arg(formatInt(livePl2W) + "W")))
    lines.push(strings.t("tooltip.hint"))
    return lines.join("\n")
  }

  function activePresetLabel() {
    if (activePreset && Logic.PRESETS[activePreset]) return strings.t("preset." + activePreset)
    return strings.t("preset.custom")
  }

  function fanSummaryValue() {
    return fanBadgeText() + " · " + strings.t("fan.mode." + effectiveFanMode)
  }

  function cycleBarMode() {
    var modes = ["Compact", "Full", "Icon"]
    var idx = modes.indexOf(barMode)
    var next = modes[(idx + 1) % modes.length]
    settings = Object.assign({}, settings, { barMode: next })
    if (bar && bar.shell) bar.shell.updateEntryInline(moduleName, settings)
  }

  function saveState() {
    hasSavedState = true
    var payload = Logic.serializeState({
      activePreset: activePreset,
      fanMode: fanMode,
      manualFanPct: manualFanPct,
      pl1W: pendingPl1W,
      pl2W: pendingPl2W,
      curvePoints: curvePoints
    })
    stateFile.setText(payload)
  }

  function updateBoundsFromValues(min1Uw, max1Uw, min2Uw, max2Uw) {
    var toW = function(uw, fallback) {
      var n = Number(uw)
      return isFinite(n) && n > 0 ? Math.round(n / 1000000) : fallback
    }
    var min1 = toW(min1Uw, hwBounds.minPl1W)
    var max1 = Math.max(min1, toW(max1Uw, hwBounds.maxPl1W))
    var min2 = toW(min2Uw, hwBounds.minPl2W)
    var max2 = Math.max(min2, toW(max2Uw, hwBounds.maxPl2W))
    hwBounds = { minPl1W: min1, maxPl1W: max1, minPl2W: min2, maxPl2W: max2 }
    var clamped = Logic.clampRaplLimits(pendingPl1W, pendingPl2W, hwBounds)
    pendingPl1W = clamped.pl1W
    pendingPl2W = clamped.pl2W
  }

  function enqueueCmd(argv, tag) {
    _queueBusy = true
    _cmdQueue.push({ argv: argv, tag: tag || "" })
    drainQueue()
  }

  function drainQueue() {
    if (controlProc.running) return
    if (_cmdQueue.length === 0) {
      _queueBusy = false
      return
    }
    var next = _cmdQueue.shift()
    _activeCmdTag = next.tag
    controlProc.command = next.argv
    controlProc.running = true
  }

  function powerSourceArg() {
    return UPower.onBattery ? "battery" : "ac"
  }

  function triggerFreshCurveApply() {
    appliedCurvePct = -1
    lastPeakTempC = -1
    smoothedTempC = -1
    if (cpuTempPath !== "") {
      _pendingCurveApply = true
      cpuTempFile.reload()
    } else {
      evaluateAndApplyCurve(true)
    }
  }

  function enqueueAuxFanSpeed(pct, tag) {
    if (!hasRootHelper || coolingAuxCurPath === "") return
    enqueueCmd(["sudo", "-n", ctlBin, "set-aux-fan", String(pct)], tag || "fan")
  }

  function setTdpNow(limits) {
    pendingPl1W = limits.pl1W
    pendingPl2W = limits.pl2W
    livePl1W = limits.pl1W
    livePl2W = limits.pl2W
    enqueueCmd(["sudo", "-n", ctlBin, "set-tdp", String(limits.pl1W * 1000000), String(limits.pl2W * 1000000)], "tdp")
  }

  // After login or a shell restart, finish applying the remembered preset if the system profile
  // still matches it; otherwise drop the label instead of showing a preset that is not in effect.
  function reconcileRestoredPreset(profile) {
    if (!_presetRestorePending || !savedStateLoaded || profile === "") return
    _presetRestorePending = false
    var preset = Logic.PRESETS[activePreset]
    if (!preset) return
    if (profile !== preset.systemProfile) {
      activePreset = ""
      saveState()
      return
    }
    if (hasPanafan && ecMode !== preset.ecMode) {
      ecMode = preset.ecMode
      _ecFanProfile = preset.ecMode === "perf" ? "cool" : "quiet"
      enqueueCmd(["panafanpwr", "power-mode", preset.ecMode], "ec")
    }
    if (hasRootHelper) setTdpNow(Logic.clampRaplLimits(preset.pl1W, preset.pl2W, hwBounds))
  }

  function profileName(profile) {
    switch (profile) {
      case PowerProfile.PowerSaver: return "power-saver"
      case PowerProfile.Performance: return "performance"
      default: return "balanced"
    }
  }

  function releaseOverrideToAuto(nextProfile, resolvedAutoMode) {
    var autoMode = (resolvedAutoMode === "cool" || resolvedAutoMode === "quiet")
      ? resolvedAutoMode
      : Logic.autoFanModeForProfile(nextProfile, ecMode)
    if (autoMode !== "cool" && autoMode !== "quiet") return
    fanMode = autoMode
    activePreset = ""
    appliedCurvePct = -1
    lastPeakTempC = -1
    _overrideProfile = ""
    saveState()
  }

  function handleExternalProfileChange(nextProfile) {
    if (isPreviewMode) return
    var next = String(nextProfile || "").trim().toLowerCase()
    if (Logic.SYSTEM_PROFILES.indexOf(next) === -1) return

    var prev = _lastObservedProfile
    if (prev === "") {
      _lastObservedProfile = next
      if (systemProfile === "") systemProfile = next
      if ((fanMode === "custom" || fanMode === "manual") && _overrideProfile === "") {
        _overrideProfile = next
      }
      if (discoveryDone) postProfileReconcileTimer.restart()
      return
    }

    var suppressed = _suppressAutoReleaseProfile
    if (suppressed !== "" && next === suppressed) {
      _lastObservedProfile = next
      systemProfile = next
      return
    }

    if (prev !== next) {
      if (suppressed !== "") {
        _suppressAutoReleaseProfile = ""
        suppressReleaseTimer.stop()
      }
      // han-power-tuning applies the matching RAPL limits; mirror them so the sliders are not left dirty.
      var limits = Logic.limitsForProfile(next, hwBounds)
      pendingPl1W = limits.pl1W
      pendingPl2W = limits.pl2W
      if (savedStateLoaded && Logic.shouldReleaseFanOverride(fanMode, prev, next, suppressed)) {
        releaseOverrideToAuto(next, "")
      }
      _lastObservedProfile = next
      systemProfile = next
      postProfileReconcileTimer.restart()
    }
  }

  function syncFanHardware() {
    if (!hasPanafan) return
    if (fanMode === "cool" || fanMode === "quiet") {
      lastFanWriteMs = Date.now()
      enqueueCmd(["panafanpwr", "fan-speed", "0"], "fan")
      enqueueAuxFanSpeed(0, "fan")
      enqueueCmd(["panafanpwr", "fan-profile", fanMode], "fan")
      _ecFanProfile = fanMode
    } else if (fanMode === "manual") {
      var target = Logic.snapFanSpeed(manualFanPct)
      manualFanPct = target
      lastFanWriteMs = Date.now()
      enqueueCmd(["panafanpwr", "fan-speed", String(target)], "fan")
      enqueueAuxFanSpeed(target, "fan")
      if (target === 0 && Logic.shouldEnsureQuietForZero(0, _ecFanProfile, true)) {
        enqueueCmd(["panafanpwr", "fan-profile", "quiet"], "fan")
        _ecFanProfile = "quiet"
      }
    } else if (fanMode === "custom") {
      triggerFreshCurveApply()
    }
  }

  function applyPreset(name) {
    var key = String(name || "").toLowerCase()
    var preset = Logic.PRESETS[key]
    if (!preset) return
    commandError = ""
    activePreset = key
    systemProfile = preset.systemProfile
    _lastObservedProfile = preset.systemProfile
    _overrideProfile = preset.systemProfile
    _suppressAutoReleaseProfile = preset.systemProfile
    suppressReleaseTimer.restart()
    if (hasPanafan) {
      ecMode = preset.ecMode
      _ecFanProfile = preset.ecMode === "perf" ? "cool" : "quiet"
    }
    fanMode = preset.fanMode
    var clamped = Logic.clampRaplLimits(preset.pl1W, preset.pl2W, hwBounds)
    pendingPl1W = clamped.pl1W
    pendingPl2W = clamped.pl2W
    if (hasRootHelper) {
      livePl1W = clamped.pl1W
      livePl2W = clamped.pl2W
    }
    appliedCurvePct = -1
    lastPeakTempC = -1
    saveState()

    // Use busctl directly so temporary presets do not overwrite Omarchy's remembered ac/battery default.
    enqueueCmd([
      "busctl", "set-property",
      "org.freedesktop.UPower.PowerProfiles",
      "/org/freedesktop/UPower/PowerProfiles",
      "org.freedesktop.UPower.PowerProfiles",
      "ActiveProfile", "s", preset.systemProfile
    ], "profile")
    if (hasPanafan) {
      enqueueCmd(["panafanpwr", "power-mode", preset.ecMode], "ec")
    }
    if (hasRootHelper) {
      enqueueCmd(["sudo", "-n", ctlBin, "set-tdp", String(clamped.pl1W * 1000000), String(clamped.pl2W * 1000000)], "tdp")
    }
    syncFanHardware()
  }

  function applySystemProfile(profile) {
    var p = String(profile || "").toLowerCase()
    if (Logic.SYSTEM_PROFILES.indexOf(p) === -1) return
    var prevProfile = systemProfile !== "" ? systemProfile : _lastObservedProfile
    var wasSameProfile = prevProfile === p
    var wasOverride = fanMode === "custom" || fanMode === "manual"
    commandError = ""
    systemProfile = p
    _lastObservedProfile = p
    _suppressAutoReleaseProfile = ""
    suppressReleaseTimer.stop()
    activePreset = ""
    if (wasOverride) {
      var autoMode = Logic.autoFanModeForProfile(p, ecMode)
      if (autoMode !== "") fanMode = autoMode
      appliedCurvePct = -1
      lastPeakTempC = -1
      _overrideProfile = ""
    }
    enqueueCmd(["omarchy-powerprofiles-set", powerSourceArg(), p], "profile")
    if (hasRootHelper) setTdpNow(Logic.limitsForProfile(p, hwBounds))
    saveState()
    if (wasSameProfile && wasOverride && hasPanafan) {
      syncFanHardware()
    }
  }

  function applyEcMode(mode) {
    var m = String(mode || "").toLowerCase()
    if (!hasPanafan || Logic.EC_MODES.indexOf(m) === -1) return
    commandError = ""
    ecMode = m
    _ecFanProfile = m === "perf" ? "cool" : "quiet"
    if (fanMode === "cool" || fanMode === "quiet") {
      fanMode = _ecFanProfile
    } else if (fanMode === "custom" || fanMode === "manual") {
      _overrideProfile = systemProfile !== "" ? systemProfile : _lastObservedProfile
    }
    activePreset = ""
    saveState()
    enqueueCmd(["panafanpwr", "power-mode", m], "ec")
    syncFanHardware()
  }

  function setPendingPl1(val) {
    var clamped = Logic.clampRaplLimits(val, Math.max(pendingPl2W, val), hwBounds)
    pendingPl1W = clamped.pl1W
    pendingPl2W = clamped.pl2W
  }

  function setPendingPl2(val) {
    var clamped = Logic.clampRaplLimits(pendingPl1W, val, hwBounds)
    pendingPl1W = clamped.pl1W
    pendingPl2W = clamped.pl2W
  }

  function applyTdpLimits() {
    if (!hasRootHelper) return
    commandError = ""
    var clamped = Logic.clampRaplLimits(pendingPl1W, pendingPl2W, hwBounds)
    pendingPl1W = clamped.pl1W
    pendingPl2W = clamped.pl2W
    activePreset = ""
    saveState()

    var switchedEc = false
    if (hasPanafan && ecMode === "eco") {
      ecMode = "perf"
      _ecFanProfile = "cool"
      if (fanMode === "cool" || fanMode === "quiet") fanMode = "cool"
      switchedEc = true
      enqueueCmd(["panafanpwr", "power-mode", "perf"], "ec")
    }
    applyingTdp = true
    enqueueCmd(["sudo", "-n", ctlBin, "set-tdp", String(clamped.pl1W * 1000000), String(clamped.pl2W * 1000000)], "tdp")
    if (switchedEc) syncFanHardware()
  }

  function applyFanMode(mode) {
    var m = String(mode || "").toLowerCase()
    if (Logic.FAN_MODES.indexOf(m) === -1) return
    commandError = ""
    fanMode = m
    if (m === "custom" || m === "manual") {
      _overrideProfile = systemProfile !== "" ? systemProfile : _lastObservedProfile
    } else {
      _overrideProfile = ""
    }
    if (activePreset && Logic.PRESETS[activePreset] && Logic.PRESETS[activePreset].fanMode !== m) {
      activePreset = ""
    }
    saveState()
    syncFanHardware()
  }

  function applyManualFanSpeed(pct) {
    var target = Logic.snapFanSpeed(pct)
    commandError = ""
    fanMode = "manual"
    manualFanPct = target
    _overrideProfile = systemProfile !== "" ? systemProfile : _lastObservedProfile
    activePreset = ""
    saveState()
    if (!hasPanafan) return
    lastFanWriteMs = Date.now()
    enqueueCmd(["panafanpwr", "fan-speed", String(target)], "fan")
    enqueueAuxFanSpeed(target, "fan")
    if (target === 0 && Logic.shouldEnsureQuietForZero(0, _ecFanProfile, true)) {
      enqueueCmd(["panafanpwr", "fan-profile", "quiet"], "fan")
      _ecFanProfile = "quiet"
    }
  }

  function updateCurvePoint(index, deltaTemp, deltaSpeed) {
    var next = []
    for (var i = 0; i < curvePoints.length; i++) {
      var pt = curvePoints[i]
      if (i === index) {
        next.push({ temp: pt.temp + deltaTemp, speed: pt.speed + deltaSpeed })
      } else {
        next.push({ temp: pt.temp, speed: pt.speed })
      }
    }
    curvePoints = Logic.normalizeCurvePoints(next)
    saveState()
    if (fanMode === "custom") evaluateAndApplyCurve(true)
  }

  function resetCurveDefaults() {
    curvePoints = Logic.cloneDefaultCurve()
    appliedCurvePct = -1
    lastPeakTempC = -1
    saveState()
    if (fanMode === "custom") evaluateAndApplyCurve(true)
  }

  function evaluateAndApplyCurve(forceApply) {
    if (fanMode !== "custom") return
    var nowMs = Date.now()
    var runningMs = _fanRunningSinceMs > 0 ? nowMs - _fanRunningSinceMs : 0
    var tempC = smoothedTempC >= 0 ? smoothedTempC : cpuTempC
    // No reading yet (startup): leave the fan alone instead of treating it as cold.
    if (tempC < 0) return
    var res = Logic.evaluateFanCurve(tempC, curvePoints, forceApply ? -1 : appliedCurvePct, lastPeakTempC, hysteresisC, runningMs)
    lastPeakTempC = res.nextPeakTempC
    evaluatedTargetPct = res.speedPct
    if (!hasPanafan) return
    if (res.speedPct <= 0) _fanRunningSinceMs = 0
    else if (_fanRunningSinceMs <= 0) _fanRunningSinceMs = nowMs

    // Only a cooling state read after the last write has settled can prove drift.
    var primaryDrifted = _coolingSampleMs - lastFanWriteMs >= 1500 && coolingCurPct >= 0 && Math.abs(coolingCurPct - res.speedPct) >= 2
    var auxDrifted = _auxSampleMs - lastFanWriteMs >= 1500 && coolingAuxCurPath !== "" && coolingAuxPct >= 0 && Math.abs(coolingAuxPct - res.speedPct) >= 2
    var ensureQuiet = res.speedPct === 0 && Logic.shouldEnsureQuietForZero(res.speedPct, _ecFanProfile, forceApply)
    if (forceApply || res.changed || primaryDrifted || auxDrifted || ensureQuiet) {
      appliedCurvePct = res.speedPct
      lastFanWriteMs = Date.now()
      if (forceApply || res.changed || primaryDrifted || ensureQuiet) {
        enqueueCmd(["panafanpwr", "fan-speed", String(res.speedPct)], "reconcile")
      }
      if (forceApply || res.changed || auxDrifted) {
        enqueueAuxFanSpeed(res.speedPct, "reconcile")
      }
      if (ensureQuiet) {
        enqueueCmd(["panafanpwr", "fan-profile", "quiet"], "reconcile")
        _ecFanProfile = "quiet"
      }
    }
  }

  function reconcileFanDrift() {
    if (!savedStateLoaded || !hasPanafan || commandBusy || _wakePendingCheck || resumeReconcileTimer.running) return
    if (Date.now() - lastFanWriteMs < 1500) return
    if (fanMode === "custom") {
      evaluateAndApplyCurve(false)
    } else if (fanMode === "manual") {
      var target = Logic.snapFanSpeed(manualFanPct)
      var primaryDrifted = coolingCurPct >= 0 && Math.abs(coolingCurPct - target) >= 2
      var auxDrifted = coolingAuxCurPath !== "" && coolingAuxPct >= 0 && Math.abs(coolingAuxPct - target) >= 2
      if (target > 0 && (primaryDrifted || auxDrifted)) {
        lastFanWriteMs = Date.now()
        if (primaryDrifted) {
          enqueueCmd(["panafanpwr", "fan-speed", String(target)], "reconcile")
        }
        if (auxDrifted) {
          enqueueAuxFanSpeed(target, "reconcile")
        }
      } else if (target === 0 && coolingCurState === 0 && coolingAuxState > 0) {
        lastFanWriteMs = Date.now()
        enqueueAuxFanSpeed(0, "reconcile")
      }
    } else if ((fanMode === "cool" || fanMode === "quiet") && coolingCurState === 0 && coolingAuxState > 0) {
      lastFanWriteMs = Date.now()
      enqueueAuxFanSpeed(0, "reconcile")
    }
  }

  function refreshStatusProcesses() {
    if (hasPanafan && !panafanStatusProc.running) panafanStatusProc.running = true
    if (!hasPanafan && !powerListProc.running) powerListProc.running = true
    if (!hasRootHelper && !probeProc.running) probeProc.running = true
  }

  function handleWakeRecovery() {
    if (isPreviewMode) return
    _preSleepProfile = systemProfile !== "" ? systemProfile : _lastObservedProfile
    _wakePendingCheck = true
    _suppressAutoReleaseProfile = ""
    suppressReleaseTimer.stop()
    lastPeakTempC = -1
    appliedCurvePct = -1
    if (opened) close()
    resumeReconcileTimer.restart()
  }

  function sampleTick() {
    var nowMs = Date.now()
    var wakeJump = _lastSampleMs > 0 && Math.abs(nowMs - _lastSampleMs) > Math.max(15000, sampleTimer.interval * 3)
    _lastSampleMs = nowMs
    if (wakeJump) {
      handleWakeRecovery()
      return
    }
    if (resumeReconcileTimer.running) return

    if (cpuTempPath !== "" && (opened || fanMode === "custom")) cpuTempFile.reload()
    if (coolingCurPath !== "") coolingCurFile.reload()
    if (coolingAuxCurPath !== "") coolingAuxCurFile.reload()
    if (opened) {
      if (acOnlinePath !== "") acOnlineFile.reload()
      if (batStatusPath !== "") batStatusFile.reload()
    }
    if (opened || barMode === "Full") {
      if (raplPl1Path !== "") raplPl1File.reload()
      if (raplPl2Path !== "") raplPl2File.reload()
    }
    if (opened && !commandBusy) {
      if (hasPanafan && !panafanStatusProc.running) panafanStatusProc.running = true
      if (!hasPanafan && !powerListProc.running) powerListProc.running = true
    }
  }

  function refreshAll() {
    sampleTick()
    refreshStatusProcesses()
  }

  function barPressed(buttonCode) {
    if (buttonCode === Qt.RightButton) cycleBarMode()
    else toggle()
  }

  visible: true
  implicitWidth: barButton.implicitWidth
  implicitHeight: barButton.implicitHeight

  onOpenedChanged: {
    if (opened) {
      commandError = ""
      refreshAll()
      Qt.callLater(function() { keyCatcher.forceActiveFocus() })
    }
  }

  Component.onCompleted: {
    stateFile.reload()
    discoveryProc.running = true
  }

  Component.onDestruction: {
    sampleTimer.stop()
    postProfileReconcileTimer.stop()
    suppressReleaseTimer.stop()
    resumeReconcileTimer.stop()
  }

  Connections {
    target: PowerProfiles
    function onProfileChanged() {
      root.handleExternalProfileChange(root.profileName(PowerProfiles.profile))
    }
  }

  Connections {
    target: root.bar
    function onSessionLockedChanged() {
      if (root.bar && root.bar.sessionLocked && root.opened) root.close()
      else if (root.bar && !root.bar.sessionLocked) root.sampleTick()
    }
  }

  // ---- Background Loop & Post-Profile / Post-Resume Drift Reconcile ----
  Timer {
    id: sampleTimer
    interval: root.opened ? root.openRefreshMs : (root.fanMode === "custom" ? 2500 : root.closedRefreshMs)
    repeat: true
    running: true
    onTriggered: root.sampleTick()
  }

  Timer {
    id: suppressReleaseTimer
    interval: 3000
    repeat: false
    onTriggered: root._suppressAutoReleaseProfile = ""
  }

  Timer {
    id: postProfileReconcileTimer
    interval: 350
    repeat: false
    onTriggered: {
      if (root.coolingCurPath !== "") coolingCurFile.reload()
      if (root.coolingAuxCurPath !== "") coolingAuxCurFile.reload()
      if (root.raplPl1Path !== "") raplPl1File.reload()
      if (root.raplPl2Path !== "") raplPl2File.reload()
      if (root.hasPanafan && !panafanStatusProc.running) panafanStatusProc.running = true
      if (!root.hasPanafan && !powerListProc.running) powerListProc.running = true
      if (root._suppressAutoReleaseProfile !== "") {
        if (root.fanMode === "custom") root.evaluateAndApplyCurve(true)
        else if (root.fanMode === "manual") root.syncFanHardware()
      } else {
        root.reconcileFanDrift()
      }
    }
  }

  // Refresh live state after panafanpwrd-resume.service runs; panafanStatusProc completes wake recovery.
  Timer {
    id: resumeReconcileTimer
    interval: 750
    repeat: false
    onTriggered: {
      if (root.isPreviewMode) {
        root._wakePendingCheck = false
        root._preSleepProfile = ""
        return
      }
      if (root.coolingCurPath !== "") coolingCurFile.reload()
      if (root.coolingAuxCurPath !== "") coolingAuxCurFile.reload()
      if (root.raplPl1Path !== "") raplPl1File.reload()
      if (root.raplPl2Path !== "") raplPl2File.reload()
      if (root.hasPanafan) {
        if (!panafanStatusProc.running) panafanStatusProc.running = true
      } else {
        root._wakePendingCheck = false
        root._preSleepProfile = ""
        if (!powerListProc.running) powerListProc.running = true
      }
    }
  }

  // ---- IPC ----
  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function setPreset(name: string): void { root.applyPreset(name) }
    function setFanMode(mode: string): void { root.applyFanMode(mode) }
    function setFanSpeed(pct: int): void { root.applyManualFanSpeed(pct) }
  }

  // ---- Persisted State ----
  FileView {
    id: stateFile
    path: root.stateFilePath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: {
      var s = Logic.parseSavedState(text())
      root.hasSavedState = s.valid
      if (s.valid) {
        root.activePreset = s.activePreset
        root.fanMode = s.fanMode
        root.manualFanPct = s.manualFanPct
        var clamped = Logic.clampRaplLimits(s.pl1W, s.pl2W, root.hwBounds)
        root.pendingPl1W = clamped.pl1W
        root.pendingPl2W = clamped.pl2W
        root._tdpSyncedFromHw = true
        root.curvePoints = s.curvePoints
        root._presetRestorePending = s.activePreset !== ""
        if (s.fanMode === "custom" || s.fanMode === "manual") {
          root._overrideProfile = root.systemProfile !== "" ? root.systemProfile : root._lastObservedProfile
        } else {
          root._overrideProfile = ""
        }
      }
      root.savedStateLoaded = true
      if (root.discoveryDone && root.fanMode === "custom" && root.appliedCurvePct < 0) root.triggerFreshCurveApply()
    }
    onLoadFailed: {
      root.hasSavedState = false
      root.savedStateLoaded = true
    }
  }

  // ---- Sysfs Telemetry FileViews ----
  FileView {
    id: cpuTempFile
    path: root.cpuTempPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var v = Number(String(text()).trim()) / 1000
      root.cpuTempC = isFinite(v) && v > 0 ? v : -1
      root.smoothedTempC = Logic.smoothTemperature(root.smoothedTempC, root.cpuTempC)
      if (root._pendingCurveApply) {
        root._pendingCurveApply = false
        if (root.fanMode === "custom" && !root._wakePendingCheck && !resumeReconcileTimer.running) root.evaluateAndApplyCurve(true)
      } else if (root.savedStateLoaded && root.fanMode === "custom" && !root.commandBusy && !root._wakePendingCheck && !resumeReconcileTimer.running) {
        root.evaluateAndApplyCurve(false)
      }
    }
    onLoadFailed: {
      root.cpuTempC = -1
      root.smoothedTempC = -1
    }
  }

  FileView {
    id: coolingCurFile
    path: root.coolingCurPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var n = parseInt(String(text()).trim(), 10)
      root.coolingCurState = isFinite(n) && n >= 0 ? n : -1
      root._coolingSampleMs = Date.now()
      root.reconcileFanDrift()
    }
    onLoadFailed: root.coolingCurState = -1
  }

  FileView {
    id: coolingMaxFile
    path: root.coolingMaxPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var n = parseInt(String(text()).trim(), 10)
      if (isFinite(n) && n > 0) root.coolingMaxState = n
    }
  }

  FileView {
    id: coolingAuxCurFile
    path: root.coolingAuxCurPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var n = parseInt(String(text()).trim(), 10)
      root.coolingAuxState = isFinite(n) && n >= 0 ? n : -1
      root._auxSampleMs = Date.now()
      root.reconcileFanDrift()
    }
    onLoadFailed: root.coolingAuxState = -1
  }

  FileView {
    id: coolingAuxMaxFile
    path: root.coolingAuxMaxPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var n = parseInt(String(text()).trim(), 10)
      if (isFinite(n) && n > 0) root.coolingAuxMaxState = n
    }
  }

  FileView {
    id: raplPl1File
    path: root.raplPl1Path
    watchChanges: false
    printErrors: false
    onLoaded: {
      var n = Number(String(text()).trim())
      if (isFinite(n) && n > 0) {
        root.livePl1W = Math.round(n / 1000000)
        if (!root._tdpSyncedFromHw) {
          root.pendingPl1W = Logic.clampRaplLimits(root.livePl1W, root.pendingPl2W, root.hwBounds).pl1W
        }
      }
    }
  }

  FileView {
    id: raplPl2File
    path: root.raplPl2Path
    watchChanges: false
    printErrors: false
    onLoaded: {
      var n = Number(String(text()).trim())
      if (isFinite(n) && n > 0) {
        root.livePl2W = Math.round(n / 1000000)
        if (!root._tdpSyncedFromHw) {
          root.pendingPl2W = Logic.clampRaplLimits(root.pendingPl1W, root.livePl2W, root.hwBounds).pl2W
        }
      }
    }
  }

  FileView {
    id: raplMinPl1File
    path: root.raplMinPl1Path
    watchChanges: false
    printErrors: false
    onLoaded: root.updateBoundsFromValues(text(), -1, -1, -1)
  }

  FileView {
    id: raplMaxPl1File
    path: root.raplMaxPl1Path
    watchChanges: false
    printErrors: false
    onLoaded: root.updateBoundsFromValues(-1, text(), -1, -1)
  }

  FileView {
    id: raplMinPl2File
    path: root.raplMinPl2Path
    watchChanges: false
    printErrors: false
    onLoaded: root.updateBoundsFromValues(-1, -1, text(), -1)
  }

  FileView {
    id: raplMaxPl2File
    path: root.raplMaxPl2Path
    watchChanges: false
    printErrors: false
    onLoaded: root.updateBoundsFromValues(-1, -1, -1, text())
  }

  FileView {
    id: acOnlineFile
    path: root.acOnlinePath
    watchChanges: false
    printErrors: false
    onLoaded: root.acOnline = String(text()).trim() === "1"
  }

  FileView {
    id: batStatusFile
    path: root.batStatusPath
    watchChanges: false
    printErrors: false
    onLoaded: root.batStatus = Logic.sanitizeLabel(text(), 24)
  }

  // ---- Processes ----
  Process {
    id: discoveryProc
    command: ["bash", root.pluginDir + "/discover-power.sh"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var d = Logic.parseDiscovery(text)
        root.cpuTempPath = d.cpuTempPath
        root.coolingCurPath = d.coolingCurPath
        root.coolingMaxPath = d.coolingMaxPath
        root.coolingAuxCurPath = d.coolingAuxCurPath
        root.coolingAuxMaxPath = d.coolingAuxMaxPath
        root.raplPl1Path = d.raplPl1Path
        root.raplPl2Path = d.raplPl2Path
        root.raplMinPl1Path = d.raplMinPl1Path
        root.raplMaxPl1Path = d.raplMaxPl1Path
        root.raplMinPl2Path = d.raplMinPl2Path
        root.raplMaxPl2Path = d.raplMaxPl2Path
        root.acOnlinePath = d.acOnlinePath
        root.batStatusPath = d.batStatusPath
        root.hasPanafan = d.hasPanafan
        root.hasRootHelper = d.hasRootHelper
        root.discoveryDone = true

        if (root.coolingMaxPath !== "") coolingMaxFile.reload()
        if (root.coolingAuxMaxPath !== "") coolingAuxMaxFile.reload()
        if (root.raplMinPl1Path !== "") raplMinPl1File.reload()
        if (root.raplMaxPl1Path !== "") raplMaxPl1File.reload()
        if (root.raplMinPl2Path !== "") raplMinPl2File.reload()
        if (root.raplMaxPl2Path !== "") raplMaxPl2File.reload()
        if (root.raplPl1Path !== "") raplPl1File.reload()
        if (root.raplPl2Path !== "") raplPl2File.reload()
        root.refreshAll()
        if (root.savedStateLoaded && root.fanMode === "custom" && root.appliedCurvePct < 0) {
          root.triggerFreshCurveApply()
        }
      }
    }
  }

  Process {
    id: probeProc
    command: ["sudo", "-n", root.ctlBin, "probe"]
    onExited: function(exitCode) {
      if (exitCode === 0) {
        root.hasRootHelper = true
        if (root.coolingAuxCurPath !== "") coolingAuxCurFile.reload()
        if (root.raplPl1Path !== "") raplPl1File.reload()
        if (root.raplPl2Path !== "") raplPl2File.reload()
      }
    }
  }

  Process {
    id: panafanStatusProc
    command: ["panafanpwr", "status", "--json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (root.commandBusy) return
        var parsed = Logic.parsePanafanStatus(text)
        var prevProfile = root.systemProfile !== "" ? root.systemProfile : root._lastObservedProfile
        if (parsed.mode !== "") root.ecMode = parsed.mode
        if (parsed.systemProfile !== "") {
          if (root._suppressAutoReleaseProfile === "" || parsed.systemProfile === root._suppressAutoReleaseProfile) {
            root.systemProfile = parsed.systemProfile
          }
          if (root._lastObservedProfile === "") {
            root._lastObservedProfile = parsed.systemProfile
          }
          if ((root.fanMode === "custom" || root.fanMode === "manual") && root._overrideProfile === "") {
            root._overrideProfile = parsed.systemProfile
          }
        }
        root.reconcileRestoredPreset(parsed.systemProfile)
        if (parsed.systemProfile !== "" && parsed.systemProfile !== prevProfile) {
          if (root.raplPl1Path !== "") raplPl1File.reload()
          if (root.raplPl2Path !== "") raplPl2File.reload()
        }

        var resolved = Logic.resolvePanafanFanMode(parsed.fan, parsed.mode, parsed.systemProfile || root.systemProfile)
        if (resolved.ecFanProfile !== "") {
          root._ecFanProfile = resolved.ecFanProfile
        }

        if (root._wakePendingCheck) {
          var preSleep = root._preSleepProfile
          root._wakePendingCheck = false
          root._preSleepProfile = ""
          if (preSleep !== "" && parsed.systemProfile !== "" && parsed.systemProfile !== preSleep) {
            root._lastObservedProfile = parsed.systemProfile
            if (root.fanMode === "custom" || root.fanMode === "manual") {
              root.releaseOverrideToAuto(parsed.systemProfile, resolved.mode)
            } else if (resolved.mode === "cool" || resolved.mode === "quiet") {
              root.fanMode = resolved.mode
            }
            return
          } else if (root.fanMode === "custom" || root.fanMode === "manual") {
            if (parsed.systemProfile !== "") root._lastObservedProfile = parsed.systemProfile
            root.syncFanHardware()
            return
          }
        }

        if (root.fanMode === "cool" || root.fanMode === "quiet") {
          if (resolved.mode === "cool" || resolved.mode === "quiet") {
            root.fanMode = resolved.mode
          } else if (!root.hasSavedState && resolved.mode === "manual") {
            root.fanMode = "manual"
            root.manualFanPct = resolved.manualPct
          }
        } else if (
          (root.fanMode === "custom" || root.fanMode === "manual") &&
          !root.commandBusy &&
          root._suppressAutoReleaseProfile === "" &&
          (resolved.mode === "cool" || resolved.mode === "quiet") &&
          Logic.shouldReleaseFanOverride(root.fanMode, root._overrideProfile, parsed.systemProfile, root._suppressAutoReleaseProfile)
        ) {
          root._lastObservedProfile = parsed.systemProfile
          root.releaseOverrideToAuto(parsed.systemProfile, resolved.mode)
        }
        if (parsed.systemProfile !== "" && (root._suppressAutoReleaseProfile === "" || parsed.systemProfile === root._suppressAutoReleaseProfile)) {
          root._lastObservedProfile = parsed.systemProfile
        }
      }
    }
  }

  Process {
    id: powerListProc
    command: ["omarchy-powerprofiles-list", "--active-state"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (root.commandBusy) return
        var lines = String(text || "").split("\n")
        for (var i = 0; i < lines.length; i++) {
          var parts = lines[i].trim().split(/\t+/)
          if (parts.length >= 2 && parts[1] === "1") {
            var nextProfile = Logic.sanitizeLabel(parts[0], 24).toLowerCase()
            var changed = nextProfile !== "" && nextProfile !== root.systemProfile
            root.systemProfile = nextProfile
            if (changed) {
              if (root.raplPl1Path !== "") raplPl1File.reload()
              if (root.raplPl2Path !== "") raplPl2File.reload()
            }
            break
          }
        }
      }
    }
  }

  Process {
    id: controlProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var msg = Logic.sanitizeLabel(text, 120)
        if (msg !== "") controlProc._lastStderr = msg
      }
    }
    property string _lastStderr: ""
    onStarted: _lastStderr = ""
    onExited: function(exitCode) {
      var tag = root._activeCmdTag
      if (exitCode !== 0 && tag !== "reconcile") {
        var detail = _lastStderr !== "" ? _lastStderr : ("exit " + exitCode)
        root.commandError = strings.t("error.command").arg(Logic.neutralizeMarkup(detail))
      }
      if (tag === "tdp") {
        root.applyingTdp = false
        if (root.raplPl1Path !== "") raplPl1File.reload()
        if (root.raplPl2Path !== "") raplPl2File.reload()
      } else if (tag === "profile") {
        if (root.raplPl1Path !== "") raplPl1File.reload()
        if (root.raplPl2Path !== "") raplPl2File.reload()
        if (root.hasPanafan && root._suppressAutoReleaseProfile !== "" && (root.fanMode === "custom" || root.fanMode === "manual")) {
          root._needsReconcile = true
        }
      } else if (tag === "ec") {
        if (root.hasPanafan && (root.fanMode === "custom" || root.fanMode === "manual")) {
          root._needsReconcile = true
        }
      }
      root.drainQueue()
      if (!root.commandBusy) {
        root.applyingTdp = false
        if (root.coolingCurPath !== "") coolingCurFile.reload()
        if (root.coolingAuxCurPath !== "") coolingAuxCurFile.reload()
        if (root.hasPanafan && !panafanStatusProc.running) panafanStatusProc.running = true
        else if (!root.hasPanafan && !powerListProc.running) powerListProc.running = true
        if (root._needsReconcile) {
          root._needsReconcile = false
          postProfileReconcileTimer.restart()
        }
      }
    }
  }

  // ---- Bar Button ----
  WidgetButton {
    id: barButton
    anchors.fill: parent
    bar: root.bar
    text: root.barLabel()
    fontSize: root.iconOnly ? Style.bar.iconFont : Style.font.caption
    horizontalMargin: root.iconOnly ? 0 : 6
    active: root.overrideActive
    activeColor: root.accent
    tooltipText: root.tooltipText()
    onPressed: function(buttonCode) { root.barPressed(buttonCode) }
  }

  // ---- Aligned Popup Panel ----
  KeyboardPanel {
    id: panel
    anchorItem: barButton
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(panelColumn.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(text) {
        if (text === "r" || text === "R") root.refreshAll()
      }

      Column {
        id: panelColumn
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // Header
        Item {
          width: parent.width
          implicitHeight: Math.max(titleTxt.implicitHeight, refreshBtn.implicitHeight)

          PlainText {
            id: titleTxt
            anchors.left: parent.left
            anchors.right: refreshBtn.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("title")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
            elide: Text.ElideRight
          }

          PanelActionButton {
            id: refreshBtn
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: "󰑐"
            tooltipText: strings.t("tooltip.refresh")
            foreground: root.foreground
            hoverColor: root.accent
            fontFamily: root.fontFamily
            onClicked: root.refreshAll()
          }
        }

        PlainText {
          visible: root.commandError !== ""
          width: parent.width
          text: root.commandError
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        // ---------- Presets (4 equal chips) ----------
        Column {
          width: parent.width
          spacing: Style.space(6)

          PanelSeparator { foreground: root.foreground }

          SectionHeading {
            title: strings.t("section.presets")
            value: root.activePresetLabel()
          }

          ChipRow {
            width: parent.width
            value: root.activePreset
            options: [
              { value: "silent", label: strings.t("preset.silent") },
              { value: "cool", label: strings.t("preset.cool") },
              { value: "studio", label: strings.t("preset.studio") },
              { value: "max", label: strings.t("preset.max") }
            ]
            onPicked: function(v) { root.applyPreset(v) }
          }
        }

        // ---------- Fan Control (4 equal chips) ----------
        Column {
          width: parent.width
          spacing: Style.space(8)
          visible: root.showFanSection

          PanelSeparator { foreground: root.foreground }

          SectionHeading {
            title: strings.t("section.fan")
            value: root.fanSummaryValue()
          }

          ChipRow {
            width: parent.width
            value: root.fanMode
            options: [
              { value: "cool", label: strings.t("fan.mode.cool") },
              { value: "quiet", label: strings.t("fan.mode.quiet") },
              { value: "manual", label: strings.t("fan.mode.manual") },
              { value: "custom", label: strings.t("fan.mode.custom") }
            ]
            onPicked: function(v) { root.applyFanMode(v) }
          }

          PlainText {
            visible: root.fanMode === "cool" || root.fanMode === "quiet"
            width: parent.width
            text: strings.t("fan.autoNote")
            color: root.muted
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          // Manual Speed Slider
          Column {
            width: parent.width
            spacing: Style.space(4)
            visible: root.fanMode === "manual"

            Item {
              width: parent.width
              implicitHeight: Math.max(manualLbl.implicitHeight, manualPctTxt.implicitHeight)

              PlainText {
                id: manualLbl
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("fan.speed")
                color: root.muted
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              PlainText {
                id: manualPctTxt
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: root.formatPercent(manualSlider.dragging ? Logic.snapFanSpeed(manualSlider.liveValue) : root.manualFanPct)
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(6)

              StepperButton {
                id: manualDecBtn
                text: "−"
                stepEnabled: root.manualFanPct > 0
                anchors.verticalCenter: parent.verticalCenter
                onClicked: root.applyManualFanSpeed(root.manualFanPct - 2)
              }

              PanelSlider {
                id: manualSlider
                bar: root.bar
                width: parent.width - manualDecBtn.width - manualIncBtn.width - parent.spacing * 2
                anchors.verticalCenter: parent.verticalCenter
                minimum: 0
                maximum: 100
                step: 2
                integer: true
                value: root.manualFanPct
                onReleased: function(v) { root.applyManualFanSpeed(Logic.snapFanSpeed(v)) }
              }

              StepperButton {
                id: manualIncBtn
                text: "+"
                stepEnabled: root.manualFanPct < 100
                anchors.verticalCenter: parent.verticalCenter
                onClicked: root.applyManualFanSpeed(root.manualFanPct + 2)
              }
            }
          }

          // Custom 4-Point Curve
          Column {
            width: parent.width
            spacing: Style.space(4)
            visible: root.fanMode === "custom"

            Item {
              width: parent.width
              implicitHeight: Math.max(curveTargetTxt.implicitHeight, resetCurveBtn.implicitHeight)

              PlainText {
                id: curveTargetTxt
                anchors.left: parent.left
                anchors.right: resetCurveBtn.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("fan.curveTarget").arg(root.formatPercent(root.evaluatedTargetPct))
                color: root.muted
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Button {
                id: resetCurveBtn
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("action.resetCurve")
                bordered: true
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(8)
                verticalPadding: Style.space(3)
                onClicked: root.resetCurveDefaults()
              }
            }

            Repeater {
              model: 4

              Item {
                id: curveRow
                required property int index
                readonly property var pt: root.curvePoints[index] || Logic.DEFAULT_CURVE[index]

                width: parent.width
                implicitHeight: Math.max(tempGroup.implicitHeight, speedGroup.implicitHeight)

                Row {
                  id: tempGroup
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(4)

                  StepperButton {
                    text: "−"
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.updateCurvePoint(curveRow.index, -2, 0)
                  }

                  PlainText {
                    width: Style.space(38)
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignRight
                    text: root.formatInt(curveRow.pt.temp) + "°"
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }

                  StepperButton {
                    text: "+"
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.updateCurvePoint(curveRow.index, 2, 0)
                  }
                }

                PlainText {
                  anchors.centerIn: parent
                  text: "->"
                  color: root.muted
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                Row {
                  id: speedGroup
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(4)

                  StepperButton {
                    text: "−"
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.updateCurvePoint(curveRow.index, 0, -2)
                  }

                  PlainText {
                    width: Style.space(38)
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignRight
                    text: root.formatInt(curveRow.pt.speed) + "%"
                    color: root.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }

                  StepperButton {
                    text: "+"
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.updateCurvePoint(curveRow.index, 0, 2)
                  }
                }
              }
            }
          }
        }

        // ---------- Power & TDP ----------
        Column {
          width: parent.width
          spacing: Style.space(8)

          PanelSeparator { foreground: root.foreground }

          SectionHeading {
            title: strings.t("section.power")
            value: formatInt(root.livePl1W) + " / " + formatInt(root.livePl2W) + " W"
          }

          Column {
            width: parent.width
            spacing: Style.space(4)

            PlainText {
              text: strings.t("label.systemProfile")
              color: root.muted
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            ChipRow {
              width: parent.width
              value: root.systemProfile
              options: [
                { value: "power-saver", label: strings.t("profile.power-saver") },
                { value: "balanced", label: strings.t("profile.balanced") },
                { value: "performance", label: strings.t("profile.performance") }
              ]
              onPicked: function(v) { root.applySystemProfile(v) }
            }
          }

          Item {
            width: parent.width
            visible: root.showFanSection
            implicitHeight: ecRow.implicitHeight

            PlainText {
              anchors.left: parent.left
              anchors.right: ecRow.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("label.ecMode")
              color: root.muted
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }

            ChipRow {
              id: ecRow
              width: Style.space(132)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              value: root.effectiveEcMode
              options: [
                { value: "eco", label: strings.t("ec.eco"), tooltip: strings.t("ec.eco.tip") },
                { value: "perf", label: strings.t("ec.perf"), tooltip: strings.t("ec.perf.tip") }
              ]
              onPicked: function(v) { root.applyEcMode(v) }
            }
          }

          WattSliderRow {
            width: parent.width
            label: strings.t("tdp.pl1")
            boundsText: strings.t("tdp.bounds").arg(root.formatInt(root.hwBounds.minPl1W)).arg(root.formatInt(root.hwBounds.maxPl1W))
            minimum: root.hwBounds.minPl1W
            maximum: root.hwBounds.maxPl1W
            value: root.pendingPl1W
            controlsEnabled: root.hasRootHelper
            onAdjusted: function(v) { root.setPendingPl1(v) }
          }

          WattSliderRow {
            width: parent.width
            label: strings.t("tdp.pl2")
            boundsText: strings.t("tdp.bounds").arg(root.formatInt(Math.max(root.pendingPl1W, root.hwBounds.minPl2W))).arg(root.formatInt(root.hwBounds.maxPl2W))
            minimum: Math.max(root.pendingPl1W, root.hwBounds.minPl2W)
            maximum: Math.max(Math.max(root.pendingPl1W, root.hwBounds.minPl2W), root.hwBounds.maxPl2W)
            value: root.pendingPl2W
            controlsEnabled: root.hasRootHelper
            onAdjusted: function(v) { root.setPendingPl2(v) }
          }

          Item {
            width: parent.width
            implicitHeight: applyTdpBtn.implicitHeight

            PlainText {
              anchors.left: parent.left
              anchors.right: applyTdpBtn.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: !root.hasRootHelper
                ? strings.t("tdp.setupHint")
                : (root.tdpDirty
                    ? strings.t("tdp.pending").arg(root.formatInt(root.pendingPl1W)).arg(root.formatInt(root.pendingPl2W))
                    : (root.effectiveEcMode === "eco" ? strings.t("tdp.ecoHint") : ""))
              visible: text !== ""
              color: root.tdpDirty && root.hasRootHelper ? root.accent : root.muted
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }

            Button {
              id: applyTdpBtn
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              enabled: root.hasRootHelper && !root.applyingTdp
              opacity: enabled ? 1 : 0.45
              text: root.applyingTdp ? strings.t("action.applying") : strings.t("action.apply")
              bordered: true
              selected: root.tdpDirty && root.hasRootHelper
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(12)
              verticalPadding: Style.space(4)
              onClicked: root.applyTdpLimits()
            }
          }
        }
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
  }

  component ChipRow: Row {
    id: crow
    property var options: []
    property string value: ""
    signal picked(string nextValue)

    spacing: Style.space(6)
    readonly property int count: Math.max(1, options.length)
    readonly property real cellWidth: (width - spacing * (count - 1)) / count

    Repeater {
      model: crow.options

      Button {
        required property var modelData
        width: crow.cellWidth
        text: String(modelData.label)
        tooltipText: modelData.tooltip ? String(modelData.tooltip) : ""
        bordered: true
        selected: String(modelData.value) === crow.value
        foreground: root.foreground
        accent: root.accent
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(4)
        verticalPadding: Style.space(5)
        onClicked: crow.picked(String(modelData.value))
      }
    }
  }

  component SectionHeading: Item {
    property string title: ""
    property string value: ""

    width: parent ? parent.width : 0
    implicitHeight: Math.max(headingText.implicitHeight, valueText.implicitHeight)

    PanelSectionHeader {
      id: headingText
      text: title
      textFormat: Text.PlainText
      foreground: root.foreground
      fontFamily: root.fontFamily
      elide: Text.ElideRight
      anchors.left: parent.left
      anchors.right: valueText.visible ? valueText.left : parent.right
      anchors.rightMargin: valueText.visible ? Style.space(8) : 0
      anchors.verticalCenter: parent.verticalCenter
    }

    PlainText {
      id: valueText
      text: value
      visible: text !== ""
      color: root.muted
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
      elide: Text.ElideRight
      width: Math.min(implicitWidth, parent.width * 0.6)
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      horizontalAlignment: Text.AlignRight
    }
  }

  component StepperButton: Button {
    property bool stepEnabled: true
    width: Style.space(24)
    height: Style.space(22)
    enabled: stepEnabled
    opacity: enabled ? 1 : 0.4
    bordered: true
    foreground: root.foreground
    accent: root.accent
    fontFamily: root.fontFamily
    fontSize: Style.font.caption
    horizontalPadding: Style.space(2)
    verticalPadding: Style.space(1)
  }

  component WattSliderRow: Column {
    id: wrow
    property string label: ""
    property string boundsText: ""
    property int minimum: 7
    property int maximum: 28
    property int value: 15
    property bool controlsEnabled: true
    signal adjusted(int nextValue)

    spacing: Style.space(2)
    opacity: controlsEnabled ? 1 : 0.45

    Item {
      width: parent.width
      implicitHeight: Math.max(wLabel.implicitHeight, wVal.implicitHeight)

      PlainText {
        id: wLabel
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: wrow.label
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }

      PlainText {
        anchors.left: wLabel.right
        anchors.leftMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        text: wrow.boundsText
        color: root.muted
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }

      PlainText {
        id: wVal
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: root.formatInt(wSlider.dragging ? wSlider.liveValue : wrow.value) + " W"
        color: root.accent
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }
    }

    PanelSlider {
      id: wSlider
      bar: root.bar
      enabled: wrow.controlsEnabled
      width: parent.width
      minimum: wrow.minimum
      maximum: Math.max(wrow.minimum, wrow.maximum)
      step: 1
      integer: true
      value: wrow.value
      onReleased: function(v) { wrow.adjusted(Math.round(v)) }
    }
  }
}
