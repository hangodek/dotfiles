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
  readonly property int idleResetMinutes: Math.max(0, Math.min(30, Number(setting("idleResetMinutes", 3)) || 0))
  readonly property bool respectInhibitors: setting("respectInhibitors", true) !== false
  readonly property bool pauseMediaOnBreak: setting("pauseMediaOnBreak", true) !== false
  readonly property bool deferNearPrayer: setting("deferNearPrayer", true) !== false

  readonly property string adzanDir: {
    var base = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    return base + "/han.adzan"
  }
  readonly property string adzanSchedulePath: adzanDir + "/schedule.json"
  readonly property string adzanLockPath: adzanDir + "/lock.json"

  property var adzanSchedule: null
  property bool prayerLockActive: false
  property bool userIdle: false
  property double lockStartedAtMs: 0
  property double lastTickMs: 0

  property var breakState: ({
    microElapsedSec: 0,
    longElapsedSec: 0,
    activeBreak: null,
    pausedUntilMs: 0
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
    : !!(root.breakState && root.breakState.activeBreak && root.breakRemainingSec > 0 && !root.prayerLockActive)

  readonly property bool isManuallyPaused: !!(root.breakState && root.breakState.pausedUntilMs > Date.now())
  readonly property int pauseRemainingSec: isManuallyPaused
    ? Math.max(0, Math.ceil((root.breakState.pausedUntilMs - Date.now()) / 1000))
    : 0

  readonly property int effectiveNextSec: root.previewNextSec >= 0 ? root.previewNextSec : (root.nextInfo ? root.nextInfo.nextInSec : 0)
  readonly property bool isApproaching: root.enabled && !root.isManuallyPaused && !root.userIdle && root.effectiveNextSec > 0 && root.effectiveNextSec <= 60

  readonly property string barLabelText: {
    if (root.bar && root.bar.vertical) {
      if (!root.enabled) return "󰔞"
      return (root.isManuallyPaused || root.userIdle) ? "󰏤" : "󱎫"
    }
    if (!root.enabled) return root.showBarCountdown ? ("󰔞  " + strings.t("widget.off")) : "󰔞"
    if (root.isManuallyPaused) {
      return root.showBarCountdown ? ("󰏤  " + Logic.formatBarCountdown(root.pauseRemainingSec)) : "󰏤"
    }
    if (root.userIdle) {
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
    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (p && p.isPlaying && p.canPause) {
        p.pause()
      }
    }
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
    var deltaSec = Math.max(0, (nowMs - root.lastTickMs) / 1000.0)
    root.lastTickMs = nowMs

    var sysLocked = checkSystemScreenLocked()
    var lockHeldSec = 0
    if (sysLocked) {
      if (root.lockStartedAtMs <= 0) root.lockStartedAtMs = nowMs
      lockHeldSec = (nowMs - root.lockStartedAtMs) / 1000.0
    } else {
      root.lockStartedAtMs = 0
    }

    var nearestPrayerSec = Logic.nearestUpcomingPrayerSec(root.adzanSchedule, nowMs)
    var res = Logic.stepState(root.breakState, nowMs, deltaSec, {
      userIdle: root.userIdle || sysLocked,
      prayerLockActive: root.prayerLockActive,
      nearestPrayerSec: nearestPrayerSec,
      lockHeldSec: lockHeldSec
    }, currentConfigObj())

    root.breakState = res.state
    root.breakRemainingSec = res.breakRemainingSec
    root.deferredByPrayer = res.deferredByPrayer
    root.nextInfo = res.next

    if (res.triggeredBreak) {
      root.popupOpen = false
      root.activeTip = Logic.pickTip(res.triggeredBreak, root.tipSeed)
      root.tipSeed += 1
      if (root.pauseMediaOnBreak) pauseActiveMedia()
    }

    scheduleNextTick()
  }

  function scheduleNextTick() {
    if (root.isPreviewMode) {
      tickTimer.stop()
      return
    }
    var fastNeeded = root.isOverlayActive
      || root.isApproaching
      || (root.popupOpen && (root.nextInfo.nextInSec <= 120 || root.isManuallyPaused))
    tickTimer.interval = fastNeeded ? 1000 : 5000
    tickTimer.restart()
  }

  function triggerBreakNow(breakType, isPreview) {
    var nowMs = Date.now()
    var cfg = normalizedCfg()
    root.popupOpen = false
    root.lastTickMs = nowMs
    root.activeTip = Logic.pickTip(breakType, root.tipSeed)
    root.tipSeed += 1
    var st = Logic.startBreakState(root.breakState, breakType, nowMs, cfg, isPreview === true)
    root.breakState = st
    root.breakRemainingSec = st.activeBreak ? st.activeBreak.durationSec : 0
    if (!isPreview && root.pauseMediaOnBreak) pauseActiveMedia()
    scheduleNextTick()
  }

  function applyTimingReset(microSec, longSec, pausedUntilMs) {
    var nowMs = Date.now()
    root.lastTickMs = nowMs
    root.breakState = {
      microElapsedSec: microSec,
      longElapsedSec: longSec,
      activeBreak: null,
      pausedUntilMs: pausedUntilMs
    }
    root.breakRemainingSec = 0
    root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())
    scheduleNextTick()
  }

  function emergencyDismissBreak() {
    var st = Logic.finishActiveBreakState(root.breakState)
    applyTimingReset(st.microElapsedSec, st.longElapsedSec, st.pausedUntilMs)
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
    if (root.idleResetMinutes > 0) lines.push(strings.t("widget.tooltipIdleActive").arg(Commons.I18n.formatNumber(root.idleResetMinutes)))
    lines.push(strings.t("widget.tooltipHint"))
    return lines.join("\n")
  }

  function initStartup() {
    if (root.lastTickMs > 0) return
    root.lastTickMs = Date.now()
    if (root.isPreviewMode) {
      root.activeTip = Logic.pickTip(root.previewBreakType || "micro", 0)
      return
    }
    adzanScheduleFile.reload()
    adzanLockFile.reload()
    root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())
    scheduleNextTick()
  }

  onEnabledChanged: if (!isPreviewMode) {
    if (!enabled) emergencyDismissBreak()
    else resumeBreakTimers()
  }
  onMicroIntervalMinutesChanged: if (!isPreviewMode) root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())
  onLongIntervalMinutesChanged: if (!isPreviewMode) root.nextInfo = Logic.computeNextInfo(root.breakState, normalizedCfg())

  onBarChanged: if (root.bar) root.initStartup()
  Component.onCompleted: root.initStartup()

  IdleMonitor {
    id: idleMonitor
    enabled: !root.isPreviewMode && root.enabled && root.idleResetMinutes > 0
    timeout: Math.max(30, root.idleResetMinutes * 60)
    respectInhibitors: root.respectInhibitors
    onIsIdleChanged: {
      if (isIdle) {
        root.userIdle = true
        // User has already been away for `idleResetMinutes` — reset timers immediately.
        root.breakState = {
          microElapsedSec: 0,
          longElapsedSec: 0,
          activeBreak: null,
          pausedUntilMs: root.breakState.pausedUntilMs || 0
        }
        root.breakRemainingSec = 0
        root.nextInfo = Logic.computeNextInfo(root.breakState, root.normalizedCfg())
      } else {
        root.userIdle = false
        root.lastTickMs = Date.now()
        root.stepTimersNow()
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
    dimmed: !root.enabled || root.isManuallyPaused || root.userIdle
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

      WheelScroll { flickable: cardScroll }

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
                if (root.userIdle) return strings.t("panel.idleState")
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
            labelText: strings.t("panel.prefIdleReset")
            valueText: root.idleResetMinutes > 0
              ? strings.t("panel.valMin").arg(Commons.I18n.formatNumber(root.idleResetMinutes))
              : strings.t("panel.valOff")
            onActivated: root.cycleSetting("idleResetMinutes", [0, 2, 3, 5], root.idleResetMinutes)
          }

          PrefToggleRow {
            visible: root.idleResetMinutes > 0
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
            labelText: strings.t("panel.prefDeferPrayer")
            checked: root.deferNearPrayer
            onToggled: root.updateSettings({ deferNearPrayer: !root.deferNearPrayer })
          }
        }
      }
    }
  }
}
