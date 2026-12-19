import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BreakLogic.js" as Logic

BarWidget {
  id: root
  moduleName: "han.break"

  // Optional preview hooks for `omarchy agent look plugin --set ...`
  property int previewNextSec: -1
  property string previewBreakType: ""
  property int previewBreakRemainingSec: -1

  readonly property bool isPreviewMode: previewNextSec >= 0 || previewBreakType !== "" || previewBreakRemainingSec >= 0

  property bool popupOpen: false
  property bool settingsExpanded: false

  readonly property bool enabled: setting("enabled", true) !== false
  readonly property bool showBarCountdown: setting("showBarCountdown", true) !== false
  readonly property int microIntervalMinutes: Math.max(5, Math.min(120, Number(setting("microIntervalMinutes", 20)) || 20))
  readonly property int microDurationSeconds: Math.max(10, Math.min(180, Number(setting("microDurationSeconds", 25)) || 25))
  readonly property int longIntervalMinutes: Math.max(microIntervalMinutes, Math.min(180, Number(setting("longIntervalMinutes", 50)) || 50))
  readonly property int longDurationSeconds: Math.max(60, Math.min(1800, Number(setting("longDurationSeconds", 600)) || 600))
  readonly property int idlePauseSeconds: {
    var v = Number(setting("idlePauseSeconds", 30))
    return Math.max(0, Math.min(300, isFinite(v) ? v : 30))
  }
  readonly property int idleResetMinutes: {
    var v = Number(setting("idleResetMinutes", 2))
    return Math.max(0, Math.min(30, isFinite(v) ? v : 2))
  }
  readonly property int idleMonitorTimeoutSec: {
    if (root.idlePauseSeconds > 0 && root.idleResetMinutes > 0)
      return Math.min(root.idlePauseSeconds, root.idleResetMinutes * 60)
    if (root.idlePauseSeconds > 0) return root.idlePauseSeconds
    if (root.idleResetMinutes > 0) return root.idleResetMinutes * 60
    return 0
  }
  readonly property bool respectInhibitors: setting("respectInhibitors", true) !== false
  readonly property bool pauseMediaOnBreak: setting("pauseMediaOnBreak", true) !== false
  readonly property bool resumeMediaAfterBreak: setting("resumeMediaAfterBreak", true) !== false
  readonly property bool deferNearPrayer: setting("deferNearPrayer", true) !== false

  readonly property string stateHome: Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
  readonly property string adzanDir: stateHome + "/han.adzan"
  readonly property string adzanSchedulePath: adzanDir + "/schedule.json"
  readonly property string adzanLockPath: adzanDir + "/lock.json"
  readonly property string breakStateDir: stateHome + "/han.break"
  readonly property string breakStatePath: breakStateDir + "/state.json"
  readonly property string sharedMediaDir: stateHome + "/han.media"
  readonly property string sharedMediaPausedPath: sharedMediaDir + "/paused.json"

  property var adzanSchedule: null
  property bool prayerLockActive: false
  property bool userIdle: false
  property bool sleeping: false
  property bool lidClosed: false
  property bool startupInitDone: false
  property double idleBackdateMs: 0
  property double lockStartedAtMs: 0
  property double lastTickMs: 0
  property double lastNonWorkMs: 0
  property double lastPersistMs: 0
  property bool stateLoaded: false
  property var writeQueue: []
  property var pausedMediaEntries: []
  property var sharedPausedEntries: []
  property bool pendingMediaResume: false

  readonly property bool hasExternalMonitor: {
    var screens = Quickshell.screens
    if (!screens) return false
    for (var i = 0; i < screens.length; i++) {
      var nm = String((screens[i] && screens[i].name) || "")
      if (nm && nm.toLowerCase().indexOf("edp") !== 0) return true
    }
    return false
  }
  readonly property bool darkLidClosed: root.lidClosed && !root.hasExternalMonitor

  property var breakState: ({
    microElapsedSec: 0,
    longElapsedSec: 0,
    activeBreak: null,
    pausedUntilMs: 0,
    awaySinceMs: 0
  })
  property int breakRemainingSec: 0
  property bool deferredByPrayer: false
  property var nextInfo: ({
    nextType: "micro",
    nextInSec: 1200,
    microLeftSec: 1200,
    longLeftSec: 3000
  })
  property var activeTip: ({})
  property int tipSeed: 0

  readonly property bool isOverlayActive: root.previewBreakRemainingSec > 0
    ? true
    : !!(root.breakState && root.breakState.activeBreak && root.breakRemainingSec > 0 && !root.prayerLockActive && !root.sleeping && !root.darkLidClosed)

  readonly property bool isManuallyPaused: !!(root.breakState && root.breakState.pausedUntilMs > Date.now())
  readonly property int pauseRemainingSec: isManuallyPaused
    ? Math.max(0, Math.ceil((root.breakState.pausedUntilMs - Date.now()) / 1000))
    : 0

  readonly property int effectiveNextSec: root.previewNextSec >= 0 ? root.previewNextSec : (root.nextInfo ? root.nextInfo.nextInSec : 0)
  readonly property bool isApproaching: root.enabled && !root.isManuallyPaused && !root.userIdle && root.effectiveNextSec > 0 && root.effectiveNextSec <= 60

  readonly property string barLabelText: {
    if (root.bar && root.bar.vertical) {
      if (!root.enabled) return "󰔞"
      return (root.isManuallyPaused || root.userIdle || root.sleeping || root.darkLidClosed) ? "󰏤" : "󱎫"
    }
    if (!root.enabled) return root.showBarCountdown ? ("󰔞  " + strings.t("widget.off")) : "󰔞"
    if (root.isManuallyPaused) {
      return root.showBarCountdown ? ("󰏤  " + Logic.formatBarCountdown(root.pauseRemainingSec)) : "󰏤"
    }
    if (root.userIdle || root.sleeping || root.darkLidClosed) {
      return root.showBarCountdown ? ("󰏤  " + strings.t("widget.idleHold")) : "󰏤"
    }
    if (!root.showBarCountdown) return "󱎫"
    return "󱎫  " + Logic.formatBarCountdown(root.effectiveNextSec)
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
  }

  component PrefToggleRow: RowLayout {
    id: tRow
    property string labelText: ""
    property bool checked: false
    signal toggled()

    width: parent.width
    spacing: Style.space(8)

    PlainText {
      Layout.fillWidth: true
      text: tRow.labelText
      color: Commons.Color.popups.text
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }

    ToggleSwitch {
      checked: tRow.checked
      foreground: Commons.Color.popups.text
      trackHeight: Style.space(16)
      onToggled: tRow.toggled()
    }
  }

  component PrefValueRow: RowLayout {
    id: vRow
    property string labelText: ""
    property string valueText: ""
    signal activated()

    width: parent.width
    spacing: Style.space(8)

    PlainText {
      Layout.fillWidth: true
      text: vRow.labelText
      color: Commons.Color.popups.text
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }

    PlainText {
      text: vRow.valueText
      color: vMouse.containsMouse ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.3)
      font.pixelSize: Style.font.caption
      font.bold: true

      MouseArea {
        id: vMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: vRow.activated()
      }
    }
  }

  function currentConfigObj() {
    return {
      enabled: root.enabled,
      microIntervalMinutes: root.microIntervalMinutes,
      microDurationSeconds: root.microDurationSeconds,
      longIntervalMinutes: root.longIntervalMinutes,
      longDurationSeconds: root.longDurationSeconds,
      idleResetMinutes: root.idleResetMinutes,
      deferNearPrayer: root.deferNearPrayer
    }
  }

  function normalizedCfg() {
    return Logic.normalizeConfig(currentConfigObj())
  }

  function updateSettings(patch) {
    var entry = { id: root.moduleName }
    for (var key in root.settings) {
      if (key !== "id") entry[key] = root.settings[key]
    }
    for (var pKey in patch) {
      if (patch[pKey] === null || patch[pKey] === undefined) delete entry[pKey]
      else entry[pKey] = patch[pKey]
    }
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, entry)
    }
  }

  function pauseActiveMedia() {
    var players = Mpris.players && Mpris.players.values ? Mpris.players.values : []
    var captured = []
    var toPause = []
    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (p && p.isPlaying && p.canPause) {
        captured.push({
          dbusName: String(p.dbusName || ""),
          identity: String(p.identity || ""),
          desktopEntry: String(p.desktopEntry || ""),
          trackTitle: String(p.trackTitle || "")
        })
        toPause.push(p)
      }
    }
    if (captured.length > 0) {
      var nowMs = Date.now()
      var merged = Logic.mergePausedEntries(root.sharedPausedEntries, root.pausedMediaEntries, root.moduleName, nowMs)
      merged = Logic.mergePausedEntries(merged, captured, root.moduleName, nowMs)
      root.pausedMediaEntries = merged
      root.sharedPausedEntries = merged
      enqueueJsonWrite(root.sharedMediaPausedPath, { updatedAtMs: nowMs, players: merged })
    }
    for (var j = 0; j < toPause.length; j++) {
      toPause[j].pause()
    }
  }

  function clearSharedPausedMedia() {
    root.pausedMediaEntries = []
    root.sharedPausedEntries = []
    root.pendingMediaResume = false
    enqueueJsonWrite(root.sharedMediaPausedPath, { updatedAtMs: Date.now(), players: [] })
  }

  function tryResumePausedMedia() {
    if (root.isPreviewMode) return
    if (root.prayerLockActive) {
      // Yield ownership of paused players to active prayer lock.
      root.pendingMediaResume = false
      root.pausedMediaEntries = []
      return
    }
    if (root.isOverlayActive) return
    if (root.sleeping || root.darkLidClosed) {
      root.pendingMediaResume = true
      return
    }
    var nowMs = Date.now()
    var combined = Logic.mergePausedEntries(root.sharedPausedEntries, root.pausedMediaEntries, root.moduleName, nowMs)
    if (combined.length === 0) {
      root.pendingMediaResume = false
      return
    }
    if (!root.resumeMediaAfterBreak) {
      clearSharedPausedMedia()
      return
    }
    var players = Mpris.players && Mpris.players.values ? Mpris.players.values : []
    var toResume = Logic.pickPlayersToResume(players, combined)
    for (var i = 0; i < toResume.length; i++) {
      toResume[i].play()
    }
    clearSharedPausedMedia()
  }

  function scheduleMediaResume() {
    if (root.isPreviewMode) return
    if (root.prayerLockActive) {
      root.pendingMediaResume = false
      root.pausedMediaEntries = []
      return
    }
    root.pendingMediaResume = true
    mediaResumeTimer.restart()
  }

  function pumpWriteQueue() {
    if (fileWriteProc.running || root.writeQueue.length === 0) return
    var nextJob = root.writeQueue.shift()
    fileWriteProc.command = [
      "sh", "-c",
      "mkdir -p \"$(dirname \"$1\")\" && tmp=\"$1.tmp.$$\" && printf '%s' \"$2\" > \"$tmp\" && mv -f \"$tmp\" \"$1\"",
      "sh", nextJob.path, nextJob.json
    ]
    fileWriteProc.running = true
  }

  function enqueueJsonWrite(path, payloadObj) {
    var json = JSON.stringify(payloadObj)
    var q = []
    for (var i = 0; i < root.writeQueue.length; i++) {
      if (root.writeQueue[i].path !== path) q.push(root.writeQueue[i])
    }
    q.push({ path: path, json: json })
    root.writeQueue = q
    pumpWriteQueue()
  }

  function persistStateNow() {
    if (root.isPreviewMode || !root.stateLoaded) return
    var nowMs = Date.now()
    root.lastPersistMs = nowMs
    enqueueJsonWrite(root.breakStatePath, {
      savedAtMs: nowMs,
      microElapsedSec: Math.round(root.breakState.microElapsedSec || 0),
      longElapsedSec: Math.round(root.breakState.longElapsedSec || 0),
      activeBreak: root.breakState.activeBreak || null,
      pausedUntilMs: root.breakState.pausedUntilMs || 0,
      awaySinceMs: root.breakState.awaySinceMs || 0
    })
  }

  function checkSystemScreenLocked() {
    if (!root.bar || !root.bar.shell) return false
    var svc = null
    if (typeof root.bar.shell.firstPartyServiceFor === "function")
      svc = root.bar.shell.firstPartyServiceFor("omarchy.lock")
    if (!svc && typeof root.bar.shell.serviceFor === "function")
      svc = root.bar.shell.serviceFor("omarchy.lock")
    return !!(svc && (svc.lockRequested === true || svc.pendingSessionLock === true))
  }

  function stepTimersNow() {
    if (root.isPreviewMode) {
      tickTimer.stop()
      return
    }
    var nowMs = Date.now()
    if (root.lastTickMs <= 0) root.lastTickMs = nowMs
    var prevTickMs = root.lastTickMs
    var deltaSec = Math.max(0, (nowMs - prevTickMs) / 1000.0)
    root.lastTickMs = nowMs

    var sysLocked = checkSystemScreenLocked()
    var lockHeldSec = 0
    if (sysLocked) {
      if (root.lockStartedAtMs <= 0) root.lockStartedAtMs = nowMs
      lockHeldSec = (nowMs - root.lockStartedAtMs) / 1000.0
    } else {
      root.lockStartedAtMs = 0
    }

    var preIdleRefundSec = 0
    if (root.userIdle && root.idleBackdateMs > 0 && !(root.breakState && root.breakState.awaySinceMs > 0)) {
      var refundAnchorMs = Math.max(root.idleBackdateMs, root.lastNonWorkMs)
      if (prevTickMs > refundAnchorMs) {
        preIdleRefundSec = Math.min(300, (prevTickMs - refundAnchorMs) / 1000.0)
      }
    }

    var nearestPrayerSec = Logic.nearestUpcomingPrayerSec(root.adzanSchedule, nowMs)
    var res = Logic.stepState(root.breakState, nowMs, deltaSec, {
      userIdle: root.userIdle,
      sysLocked: sysLocked,
      sleeping: root.sleeping,
      darkLidClosed: root.darkLidClosed,
      awaySinceMs: root.idleBackdateMs,
      preIdleRefundSec: preIdleRefundSec,
      prayerLockActive: root.prayerLockActive,
      nearestPrayerSec: nearestPrayerSec,
      lockHeldSec: lockHeldSec
    }, currentConfigObj())

    if (!res.didWork) root.lastNonWorkMs = nowMs

    var hadActive = !!(root.breakState && root.breakState.activeBreak)
    var wasPreview = !!(root.breakState && root.breakState.activeBreak && root.breakState.activeBreak.isPreview)

    root.breakState = res.state
    root.breakRemainingSec = res.breakRemainingSec
    root.deferredByPrayer = res.deferredByPrayer
    root.nextInfo = res.next

    if (res.triggeredBreak) {
      root.popupOpen = false
      root.pendingMediaResume = false
      mediaResumeTimer.stop()
      root.activeTip = Logic.pickTip(res.triggeredBreak, root.tipSeed)
      root.tipSeed += 1
      if (root.pauseMediaOnBreak && !root.sleeping && !root.darkLidClosed) pauseActiveMedia()
    }

    if (res.finishedBreak && hadActive && !wasPreview) {
      if (res.deferredByPrayer || root.prayerLockActive) {
        root.pendingMediaResume = false
        root.pausedMediaEntries = []
      } else {
        root.scheduleMediaResume()
      }
    } else if (root.pendingMediaResume && !root.isOverlayActive && !root.prayerLockActive && !root.sleeping && !root.darkLidClosed) {
      root.scheduleMediaResume()
    }

    if (res.triggeredBreak || res.finishedBreak || res.idleReset || res.preIdleRefundedSec > 0 || (nowMs - root.lastPersistMs >= 60000)) {
      persistStateNow()
    }

    scheduleNextTick()
  }

  function scheduleNextTick() {
    if (root.isPreviewMode) {
      tickTimer.stop()
      return
    }
    var hasActive = !!(root.breakState && root.breakState.activeBreak)
    if (!root.enabled && !hasActive) {
      tickTimer.stop()
      return
    }
    if ((root.sleeping || root.darkLidClosed) && !hasActive) {
      tickTimer.stop()
      return
    }
    var fastNeeded = root.isOverlayActive
      || root.isApproaching
      || (root.popupOpen && (root.isManuallyPaused || (!root.userIdle && root.nextInfo.nextInSec <= 120)))
    if (fastNeeded) {
      tickTimer.interval = 1000
      tickTimer.restart()
      return
    }
    var nowMs = Date.now()
    if (root.userIdle && !(root.popupOpen && root.isManuallyPaused)) {
      var cfg = normalizedCfg()
      var awayStart = (root.breakState && root.breakState.awaySinceMs) || root.idleBackdateMs || 0
      var wakeMs = 0
      if (awayStart > 0) {
        if ((root.breakState.microElapsedSec || 0) > 0 && cfg.idleResetSec > 0) {
          var remMicroMs = (awayStart + cfg.idleResetSec * 1000) - nowMs
          if (remMicroMs > 0) wakeMs = remMicroMs
        }
        if ((root.breakState.longElapsedSec || 0) > 0 && cfg.longResetSec > 0) {
          var remLongMs = (awayStart + cfg.longResetSec * 1000) - nowMs
          if (remLongMs > 0 && (wakeMs <= 0 || remLongMs < wakeMs)) wakeMs = remLongMs
        }
      }
      if (wakeMs > 0) {
        tickTimer.interval = Math.max(1000, Math.min(600000, wakeMs + 150))
        tickTimer.restart()
        return
      }
      tickTimer.stop()
      return
    }
    if (root.isManuallyPaused) {
      var remPauseMs = Math.max(1000, root.breakState.pausedUntilMs - nowMs + 100)
      tickTimer.interval = Math.min(60000, remPauseMs)
      tickTimer.restart()
      return
    }
    var nextIn = root.nextInfo ? root.nextInfo.nextInSec : 120
    var toFastMs = Math.max(1000, (nextIn - 59) * 1000)
    tickTimer.interval = Math.min(10000, toFastMs)
    tickTimer.restart()
  }

  function triggerBreakNow(breakType, isPreview) {
    var nowMs = Date.now()
    var cfg = normalizedCfg()
    root.popupOpen = false
    root.lastTickMs = nowMs
    root.lastNonWorkMs = nowMs
    root.activeTip = Logic.pickTip(breakType, root.tipSeed)
    root.tipSeed += 1
    var st = Logic.startBreakState(root.breakState, breakType, nowMs, cfg, isPreview === true)
    root.breakState = st
    root.breakRemainingSec = st.activeBreak ? st.activeBreak.durationSec : 0
    if (!isPreview) {
      root.pendingMediaResume = false
      mediaResumeTimer.stop()
      if (root.pauseMediaOnBreak && !root.sleeping && !root.darkLidClosed) pauseActiveMedia()
      persistStateNow()
    }
    scheduleNextTick()
  }

  function applyTimingReset(microSec, longSec, pausedUntilMs) {
    var nowMs = Date.now()
    root.lastTickMs = nowMs
    root.lastNonWorkMs = nowMs
    root.breakState = {
      microElapsedSec: microSec,
      longElapsedSec: longSec,
      activeBreak: null,
      pausedUntilMs: pausedUntilMs,
      awaySinceMs: 0
    }
    root.breakRemainingSec = 0
    root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())
    persistStateNow()
    scheduleNextTick()
  }

  function emergencyDismissBreak() {
    var hadActive = !!(root.breakState && root.breakState.activeBreak)
    var wasPreview = !!(root.breakState && root.breakState.activeBreak && root.breakState.activeBreak.isPreview)
    var st = Logic.finishActiveBreakState(root.breakState)
    applyTimingReset(st.microElapsedSec, st.longElapsedSec, st.pausedUntilMs)
    if (hadActive && !wasPreview) {
      if (root.prayerLockActive) {
        root.pendingMediaResume = false
        root.pausedMediaEntries = []
      } else {
        root.scheduleMediaResume()
      }
    }
  }

  function pauseForMinutes(minutes) {
    var mins = Math.max(1, Math.min(240, Number(minutes) || 30))
    applyTimingReset(root.breakState.microElapsedSec || 0, root.breakState.longElapsedSec || 0, Date.now() + mins * 60000)
  }

  function resumeBreakTimers() {
    applyTimingReset(root.breakState.microElapsedSec || 0, root.breakState.longElapsedSec || 0, 0)
  }

  function resetAllTimers() {
    applyTimingReset(0, 0, 0)
  }

  function cycleSetting(key, steps, currentVal) {
    var next = steps[0]
    for (var i = 0; i < steps.length; i++) {
      if (currentVal < steps[i]) {
        next = steps[i]
        break
      }
    }
    if (currentVal >= steps[steps.length - 1]) next = steps[0]
    var patch = {}
    patch[key] = next
    updateSettings(patch)
  }

  function close() {
    popupOpen = false
    scheduleNextTick()
  }

  function togglePopup() {
    if (popupOpen) close()
    else {
      popupOpen = true
      stepTimersNow()
    }
  }

  function buildTooltip() {
    if (!root.enabled) return strings.t("panel.offState")
    var lines = []
    var nextLabel = strings.t("type." + (root.nextInfo.nextType || "micro"))
    lines.push(strings.t("widget.tooltipLine").arg(nextLabel).arg(Logic.formatPanelCountdown(root.effectiveNextSec)))
    lines.push(strings.t("widget.tooltipMicro").arg(Commons.I18n.formatNumber(root.microIntervalMinutes)).arg(Logic.formatBarCountdown(root.nextInfo.microLeftSec)))
    lines.push(strings.t("widget.tooltipLong").arg(Commons.I18n.formatNumber(root.longIntervalMinutes)).arg(Logic.formatBarCountdown(root.nextInfo.longLeftSec)))
    if (root.deferredByPrayer) lines.push(strings.t("widget.tooltipDeferred"))
    if (root.idlePauseSeconds > 0 && root.idleResetMinutes > 0) {
      lines.push(strings.t("widget.tooltipIdlePauseReset").arg(Commons.I18n.formatNumber(root.idlePauseSeconds)).arg(Commons.I18n.formatNumber(root.idleResetMinutes)))
    } else if (root.idlePauseSeconds > 0) {
      lines.push(strings.t("widget.tooltipIdlePauseOnly").arg(Commons.I18n.formatNumber(root.idlePauseSeconds)))
    } else if (root.idleResetMinutes > 0) {
      lines.push(strings.t("widget.tooltipIdleActive").arg(Commons.I18n.formatNumber(root.idleResetMinutes)))
    }
    lines.push(strings.t("widget.tooltipHint"))
    return lines.join("\n")
  }

  function initStartup() {
    if (root.startupInitDone) return
    root.startupInitDone = true
    if (root.lastTickMs <= 0) root.lastTickMs = Date.now()
    if (root.lastNonWorkMs <= 0) root.lastNonWorkMs = root.lastTickMs
    if (root.isPreviewMode) {
      root.activeTip = Logic.pickTip(root.previewBreakType || "micro", 0)
      return
    }
    stateFile.reload()
    adzanScheduleFile.reload()
    adzanLockFile.reload()
    sharedPausedFile.reload()
    lidInitProc.running = true
    sleepMonitorProc.running = true
    root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())
    scheduleNextTick()
  }

  function statusJson() {
    return JSON.stringify({
      enabled: root.enabled,
      microElapsedSec: Math.round(root.breakState.microElapsedSec || 0),
      longElapsedSec: Math.round(root.breakState.longElapsedSec || 0),
      microLeftSec: root.nextInfo ? root.nextInfo.microLeftSec : 0,
      longLeftSec: root.nextInfo ? root.nextInfo.longLeftSec : 0,
      activeBreak: root.breakState.activeBreak || null,
      userIdle: root.userIdle,
      sleeping: root.sleeping,
      lidClosed: root.lidClosed,
      darkLidClosed: root.darkLidClosed,
      prayerLockActive: root.prayerLockActive,
      deferredByPrayer: root.deferredByPrayer
    })
  }

  onEnabledChanged: if (!isPreviewMode) {
    if (!enabled) emergencyDismissBreak()
    else resumeBreakTimers()
  }
  onMicroIntervalMinutesChanged: if (!isPreviewMode) root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())
  onLongIntervalMinutesChanged: if (!isPreviewMode) root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())

  onBarChanged: if (root.bar) root.initStartup()
  Component.onCompleted: root.initStartup()
  Component.onDestruction: {
    tickTimer.stop()
    mediaResumeTimer.stop()
    lidInitProc.running = false
    sleepMonitorProc.running = false
  }

  onIdleMonitorTimeoutSecChanged: if (!isPreviewMode && !idleMonitor.isIdle) idleMonitorRearmTimer.restart()

  Timer {
    id: idleMonitorRearmTimer
    interval: 10
    repeat: false
  }

  IdleMonitor {
    id: idleMonitor
    enabled: !root.isPreviewMode && root.enabled && root.idleMonitorTimeoutSec > 0 && !idleMonitorRearmTimer.running
    timeout: Math.max(10, root.idleMonitorTimeoutSec)
    respectInhibitors: root.respectInhibitors
    onIsIdleChanged: {
      if (isIdle) {
        root.userIdle = true
        root.idleBackdateMs = Date.now() - Math.max(10, root.idleMonitorTimeoutSec) * 1000
        root.stepTimersNow()
      } else {
        root.userIdle = false
        root.idleBackdateMs = 0
        root.stepTimersNow()
      }
    }
  }

  Connections {
    target: Quickshell
    function onScreensChanged() {
      if (!root.isPreviewMode) root.stepTimersNow()
    }
  }

  FileView {
    id: stateFile
    path: root.breakStatePath
    watchChanges: false
    printErrors: false
    onLoaded: {
      try {
        var parsed = JSON.parse(text())
        var rec = Logic.reconcilePersistedState(parsed, Date.now(), currentConfigObj())
        root.breakState = rec.state
        root.breakRemainingSec = rec.breakRemainingSec
        root.nextInfo = rec.next
        if (rec.state && rec.state.activeBreak) {
          root.activeTip = Logic.pickTip(rec.state.activeBreak.type, root.tipSeed)
          root.tipSeed += 1
        }
      } catch (_e) {}
      root.stateLoaded = true
      root.lastTickMs = Date.now()
      root.lastNonWorkMs = root.lastTickMs
      root.scheduleNextTick()
    }
    onLoadFailed: {
      root.stateLoaded = true
    }
  }

  Process {
    id: fileWriteProc
    onExited: root.pumpWriteQueue()
  }

  Process {
    id: lidInitProc
    command: ["busctl", "--timeout=2", "get-property", "org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "LidClosed"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var out = String(text || "").trim()
        root.lidClosed = out === "b true"
      }
    }
  }

  Process {
    id: sleepMonitorProc
    command: ["stdbuf", "-oL", "gdbus", "monitor", "--system", "--dest", "org.freedesktop.login1", "--object-path", "/org/freedesktop/login1"]
    stdout: SplitParser {
      onRead: function(line) {
        var s = String(line || "")
        if (s.indexOf("PrepareForSleep (true") !== -1) {
          root.sleeping = true
          root.stepTimersNow()
          root.persistStateNow()
        } else if (s.indexOf("PrepareForSleep (false") !== -1) {
          root.sleeping = false
          lidInitProc.running = true
          root.stepTimersNow()
          root.persistStateNow()
        } else if (s.indexOf("LidClosed") !== -1) {
          if (s.indexOf("<true>") !== -1) {
            root.lidClosed = true
            root.stepTimersNow()
            root.persistStateNow()
          } else if (s.indexOf("<false>") !== -1) {
            root.lidClosed = false
            root.stepTimersNow()
            root.persistStateNow()
          }
        }
      }
    }
  }

  FileView {
    id: adzanScheduleFile
    path: root.adzanSchedulePath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try {
        root.adzanSchedule = JSON.parse(text())
      } catch (e) {
        root.adzanSchedule = null
      }
    }
  }

  FileView {
    id: adzanLockFile
    path: root.adzanLockPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try {
        var obj = JSON.parse(text())
        root.prayerLockActive = !!(obj && obj.active === true)
        if (root.prayerLockActive && root.breakState && root.breakState.activeBreak) {
          root.emergencyDismissBreak()
        }
      } catch (e) {
        root.prayerLockActive = false
      }
    }
  }

  FileView {
    id: sharedPausedFile
    path: root.sharedMediaPausedPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try {
        var obj = JSON.parse(text())
        var list = (obj && Array.isArray(obj.players)) ? obj.players : []
        root.sharedPausedEntries = Logic.prunePausedEntries(list, Date.now(), 4 * 3600 * 1000)
      } catch (_e) {
        root.sharedPausedEntries = []
      }
    }
    onLoadFailed: {
      root.sharedPausedEntries = []
    }
  }

  Timer {
    id: mediaResumeTimer
    interval: 350
    repeat: false
    onTriggered: root.tryResumePausedMedia()
  }

  Timer {
    id: tickTimer
    repeat: false
    onTriggered: root.stepTimersNow()
  }

  ShellIpc {
    target: "han.break"
    function breakMicro(): void { root.triggerBreakNow("micro", false) }
    function breakLong(): void { root.triggerBreakNow("long", false) }
    function previewMicro(): void { root.triggerBreakNow("micro", true) }
    function previewLong(): void { root.triggerBreakNow("long", true) }
    function emergencyExit(): void { root.emergencyDismissBreak() }
    function pause(minutes: int): void { root.pauseForMinutes(minutes) }
    function pause30(): void { root.pauseForMinutes(30) }
    function resume(): void { root.resumeBreakTimers() }
    function reset(): void { root.resetAllTimers() }
    function open(): void { if (!root.popupOpen) root.togglePopup() }
    function close(): void { root.close() }
    function toggle(): void { root.togglePopup() }
    function status(): string { return root.statusJson() }
  }

  BreakOverlay {
    active: root.isOverlayActive
    isPreview: root.previewBreakRemainingSec > 0 ? true : !!(root.breakState && root.breakState.activeBreak && root.breakState.activeBreak.isPreview)
    breakType: root.previewBreakType !== "" ? root.previewBreakType : ((root.breakState && root.breakState.activeBreak) ? root.breakState.activeBreak.type : "micro")
    remainingSec: root.previewBreakRemainingSec > 0 ? root.previewBreakRemainingSec : root.breakRemainingSec
    durationSec: root.previewBreakRemainingSec > 0
      ? Math.max(root.previewBreakRemainingSec, 25)
      : ((root.breakState && root.breakState.activeBreak) ? root.breakState.activeBreak.durationSec : root.microDurationSeconds)
    tip: root.activeTip && root.activeTip.enText ? root.activeTip : Logic.pickTip("micro", 0)
    strings: strings
    fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
    onEmergencyDismissed: root.emergencyDismissBreak()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barLabelText
    centerFigures: false
    active: root.isApproaching
    dimmed: !root.enabled || root.isManuallyPaused || root.userIdle || root.sleeping || root.darkLidClosed
    tooltipText: root.buildTooltip()
    onPressed: function (mouseButton) {
      if (mouseButton === Qt.RightButton || mouseButton === Qt.MiddleButton) {
        if (root.isManuallyPaused) root.resumeBreakTimers()
        else root.pauseForMinutes(30)
      } else {
        root.togglePopup()
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(316))
    contentHeight: popup.fittedContentHeight(cardColumn.implicitHeight, Style.space(580))

    Flickable {
      id: cardScroll
      anchors.fill: parent
      contentWidth: width
      contentHeight: cardColumn.implicitHeight
      clip: true
      interactive: contentHeight > height
      boundsBehavior: Flickable.StopAtBounds

      SmoothWheel { flickable: cardScroll }

      Column {
        id: cardColumn
        width: parent.width
        spacing: Style.space(10)

        // ---------- Open Header ----------
        Column {
          width: parent.width
          spacing: Style.space(4)

          RowLayout {
            width: parent.width
            spacing: Style.space(4)

            PlainText {
              Layout.fillWidth: true
              text: strings.t("panel.header")
              color: Qt.darker(Commons.Color.popups.text, 1.4)
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1
            }

            PanelActionButton {
              iconText: root.isManuallyPaused ? "󰐊" : "󰏤"
              tooltipText: root.isManuallyPaused ? strings.t("panel.resume") : strings.t("panel.pause30")
              foreground: root.isManuallyPaused ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.25)
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: {
                if (root.isManuallyPaused) root.resumeBreakTimers()
                else root.pauseForMinutes(30)
              }
            }

            PanelActionButton {
              iconText: "󰑐"
              tooltipText: strings.t("panel.reset")
              foreground: Qt.darker(Commons.Color.popups.text, 1.25)
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.resetAllTimers()
            }

            PanelActionButton {
              iconText: "󰘮"
              tooltipText: strings.t("panel.settings")
              foreground: root.settingsExpanded ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.25)
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.settingsExpanded = !root.settingsExpanded
            }
          }

          RowLayout {
            width: parent.width
            spacing: Style.space(8)

            PlainText {
              Layout.fillWidth: true
              text: {
                if (!root.enabled) return strings.t("panel.offState")
                if (root.isManuallyPaused) return strings.t("panel.pausedState").arg(Logic.formatPanelCountdown(root.pauseRemainingSec))
                if (root.sleeping || root.darkLidClosed) return strings.t("panel.idleState")
                if (root.userIdle) {
                  return (root.breakState && (root.breakState.microElapsedSec || 0) > 0)
                    ? strings.t("panel.idlePausedState")
                    : strings.t("panel.idleState")
                }
                return root.nextInfo.nextType === "long"
                  ? strings.t("panel.nextLongIn").arg(Logic.formatPanelCountdown(root.effectiveNextSec))
                  : strings.t("panel.nextMicroIn").arg(Logic.formatPanelCountdown(root.effectiveNextSec))
              }
              color: Commons.Color.popups.text
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }
          }

          PlainText {
            visible: root.deferredByPrayer
            text: strings.t("panel.deferredHint")
            color: Commons.Color.accent
            font.pixelSize: Style.font.caption
          }
        }

        // ---------- Hairline Divider ----------
        Rectangle {
          width: parent.width
          height: Style.spacing.hairline
          color: Commons.Color.popups.text
          opacity: 0.12
        }

        // ---------- Two-tier Progress Meters (flush 2px tracks) ----------
        Column {
          width: parent.width
          spacing: Style.space(8)

          // Micro break bar
          Column {
            width: parent.width
            spacing: Style.space(4)

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              PlainText {
                Layout.fillWidth: true
                text: strings.t("panel.microRow")
                color: Commons.Color.popups.text
                font.pixelSize: Style.font.bodySmall
              }

              PlainText {
                text: Logic.formatPanelCountdown(root.nextInfo.microLeftSec) + " / " + strings.t("panel.valMin").arg(Commons.I18n.formatNumber(root.microIntervalMinutes))
                color: Qt.darker(Commons.Color.popups.text, 1.4)
                font.pixelSize: Style.font.caption
              }
            }

            Rectangle {
              width: parent.width
              height: 2
              radius: 1
              color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)

              Rectangle {
                readonly property real ratio: Math.min(1, Math.max(0, (root.breakState.microElapsedSec || 0) / Math.max(1, root.microIntervalMinutes * 60)))
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.round(parent.width * ratio)
                radius: 1
                color: Commons.Color.accent
              }
            }
          }

          // Long break bar
          Column {
            width: parent.width
            spacing: Style.space(4)

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              PlainText {
                Layout.fillWidth: true
                text: strings.t("panel.longRow")
                color: Commons.Color.popups.text
                font.pixelSize: Style.font.bodySmall
              }

              PlainText {
                text: Logic.formatPanelCountdown(root.nextInfo.longLeftSec) + " / " + strings.t("panel.valMin").arg(Commons.I18n.formatNumber(root.longIntervalMinutes))
                color: Qt.darker(Commons.Color.popups.text, 1.4)
                font.pixelSize: Style.font.caption
              }
            }

            Rectangle {
              width: parent.width
              height: 2
              radius: 1
              color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)

              Rectangle {
                readonly property real ratio: Math.min(1, Math.max(0, (root.breakState.longElapsedSec || 0) / Math.max(1, root.longIntervalMinutes * 60)))
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.round(parent.width * ratio)
                radius: 1
                color: Commons.Color.popups.text
                opacity: 0.72
              }
            }
          }
        }

        // ---------- Clean Equal Quick-Trigger Row ----------
        Row {
          width: parent.width
          spacing: Style.space(6)

          Button {
            width: Math.floor((parent.width - parent.spacing) / 2)
            text: strings.t("panel.nowButton")
            bordered: true
            fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
            fontSize: Style.font.caption
            foreground: Commons.Color.popups.text
            onClicked: root.triggerBreakNow("micro", false)
          }

          Button {
            width: Math.ceil((parent.width - parent.spacing) / 2)
            text: strings.t("panel.longNowButton")
            bordered: true
            fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
            fontSize: Style.font.caption
            foreground: Commons.Color.popups.text
            onClicked: root.triggerBreakNow("long", false)
          }
        }

        // ---------- Preferences Drawer ----------
        Column {
          visible: root.settingsExpanded
          width: parent.width
          spacing: Style.space(7)

          Rectangle {
            width: parent.width
            height: Style.spacing.hairline
            color: Commons.Color.popups.text
            opacity: 0.12
          }

          PrefToggleRow {
            labelText: strings.t("panel.prefEnabled")
            checked: root.enabled
            onToggled: root.updateSettings({ enabled: !root.enabled })
          }

          PrefToggleRow {
            labelText: strings.t("panel.prefShowBar")
            checked: root.showBarCountdown
            onToggled: root.updateSettings({ showBarCountdown: !root.showBarCountdown })
          }

          PrefValueRow {
            labelText: strings.t("panel.prefMicroInterval")
            valueText: strings.t("panel.valMin").arg(Commons.I18n.formatNumber(root.microIntervalMinutes))
            onActivated: root.cycleSetting("microIntervalMinutes", [15, 20, 25, 30], root.microIntervalMinutes)
          }

          PrefValueRow {
            labelText: strings.t("panel.prefMicroDur")
            valueText: strings.t("panel.valSec").arg(Commons.I18n.formatNumber(root.microDurationSeconds))
            onActivated: root.cycleSetting("microDurationSeconds", [20, 25, 30, 45], root.microDurationSeconds)
          }

          PrefValueRow {
            labelText: strings.t("panel.prefLongInterval")
            valueText: strings.t("panel.valMin").arg(Commons.I18n.formatNumber(root.longIntervalMinutes))
            onActivated: root.cycleSetting("longIntervalMinutes", [45, 50, 60, 75], root.longIntervalMinutes)
          }

          PrefValueRow {
            labelText: strings.t("panel.prefLongDur")
            valueText: strings.t("panel.valMin").arg(Commons.I18n.formatNumber(Math.round(root.longDurationSeconds / 60)))
            onActivated: root.cycleSetting("longDurationSeconds", [300, 480, 600, 900], root.longDurationSeconds)
          }

          PrefValueRow {
            labelText: strings.t("panel.prefIdlePause")
            valueText: root.idlePauseSeconds > 0
              ? strings.t("panel.valSec").arg(Commons.I18n.formatNumber(root.idlePauseSeconds))
              : strings.t("panel.valOff")
            onActivated: root.cycleSetting("idlePauseSeconds", [0, 15, 30, 60], root.idlePauseSeconds)
          }

          PrefValueRow {
            labelText: strings.t("panel.prefIdleReset")
            valueText: root.idleResetMinutes > 0
              ? strings.t("panel.valMin").arg(Commons.I18n.formatNumber(root.idleResetMinutes))
              : strings.t("panel.valOff")
            onActivated: root.cycleSetting("idleResetMinutes", [0, 2, 3, 5, 10], root.idleResetMinutes)
          }

          PrefToggleRow {
            visible: root.idleMonitorTimeoutSec > 0
            labelText: strings.t("panel.prefRespectInhibitors")
            checked: root.respectInhibitors
            onToggled: root.updateSettings({ respectInhibitors: !root.respectInhibitors })
          }

          PrefToggleRow {
            labelText: strings.t("panel.prefPauseMedia")
            checked: root.pauseMediaOnBreak
            onToggled: root.updateSettings({ pauseMediaOnBreak: !root.pauseMediaOnBreak })
          }

          PrefToggleRow {
            visible: root.pauseMediaOnBreak
            labelText: strings.t("panel.prefResumeMedia")
            checked: root.resumeMediaAfterBreak
            onToggled: root.updateSettings({ resumeMediaAfterBreak: !root.resumeMediaAfterBreak })
          }

          PrefToggleRow {
            labelText: strings.t("panel.prefDeferPrayer")
            checked: root.deferNearPrayer
            onToggled: root.updateSettings({ deferNearPrayer: !root.deferNearPrayer })
          }
        }
      }
    }
  }
}
