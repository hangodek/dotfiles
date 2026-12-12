import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root

  moduleName: "han.system-monitor"
  ipcTarget: "han.system-monitor"
  manageIpc: false

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  readonly property color foreground: Commons.Color.popups.text
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color warningColor: Commons.Color.warning
  readonly property color muted: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.72)
  readonly property color trackColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.12)
  readonly property color chartGrid: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.18)
  readonly property color secondary: Qt.tint(accent, Qt.rgba(foreground.r, foreground.g, foreground.b, 0.35))
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string barMode: String(setting("barMode", "Adaptive"))
  readonly property bool iconOnly: barMode === "Icon"
  readonly property real warningThreshold: Math.min(Number(setting("warningPercent", 80)), criticalThreshold - 1)
  readonly property real criticalThreshold: Math.max(Number(setting("criticalPercent", 95)), 61)
  readonly property real pressure: Math.max(metrics.cpuPercent, metrics.memoryPercent)

  readonly property bool warning: pressure >= warningThreshold
    || metrics.cpuTemperature >= 85
    || metrics.gpuTemperature >= 85
    || metrics.hottestPlatformTemp >= 85
  readonly property bool critical: pressure >= criticalThreshold
    || metrics.cpuTemperature >= 95
    || metrics.gpuTemperature >= 95
    || metrics.hottestPlatformTemp >= 95

  readonly property string heroGlyph: "󰻠"
  readonly property real temperatureFloor: 30
  readonly property real temperatureCeiling: 100

  readonly property bool hasGpuUsage: metrics.gpuPercent >= 0
  readonly property bool hasGpuClock: metrics.gpuFreqActMhz >= 0
  readonly property bool hasGpuTemperature: metrics.gpuTemperature >= 0
  readonly property bool hasGpuVram: metrics.gpuVramTotal > 0 && metrics.gpuVramUsed >= 0
  readonly property bool hasGpu: hasGpuUsage || hasGpuClock || hasGpuTemperature || hasGpuVram
  readonly property int gpuTileCount: (hasGpuUsage ? 1 : 0)
    + (hasGpuTemperature ? 1 : (hasGpuClock ? 1 : 0))
    + (hasGpuVram ? 1 : 0)

  readonly property bool hasPowerSection: metrics.hasBattery || metrics.powerProfiles.length > 0 || metrics.cpuGovernor !== ""

  property bool showAllPlatformSensors: false
  property int armedKillPid: -1
  property bool cursorActive: false
  property int selectedIndex: 0
  readonly property int actionCount: 2

  Timer {
    id: killArmTimer
    interval: 4000
    onTriggered: root.armedKillPid = -1
  }

  function percent(value) {
    return isFinite(value) && value >= 0 ? Commons.I18n.formatNumber(value, 0) + "%" : "—"
  }

  function padPercent(value) {
    if (!isFinite(value) || value < 0) return "  —"
    var text = Math.round(value) + "%"
    while (text.length < 4) text = " " + text
    return text
  }

  function padTempBarValue() {
    var t = metrics.cpuTemperature >= 0 ? metrics.cpuTemperature : metrics.hottestPlatformTemp
    if (!isFinite(t) || t < 0) return "  —"
    var deg = Math.round(t) + "°"
    while (deg.length < 4) deg = " " + deg
    return deg
  }

  function padPowerBarValue() {
    if (metrics.batteryWatts >= 0) {
      var w = metrics.batteryWatts.toFixed(1) + "W"
      while (w.length < 5) w = " " + w
      return w
    }
    return metrics.acOnline ? "  AC" : "  —"
  }

  function formatBytes(value) {
    var amount = Number(value)
    if (!isFinite(amount) || amount < 0) return "—"
    var units = ["B", "KiB", "MiB", "GiB", "TiB"]
    var index = 0
    while (amount >= 1024 && index < units.length - 1) {
      amount /= 1024
      index++
    }
    var digits = index >= 3 ? 1 : (amount >= 100 ? 0 : 1)
    return Commons.I18n.formatNumber(amount, digits) + " " + units[index]
  }

  function formatPair(used, total) {
    var totalBytes = Number(total)
    if (!isFinite(totalBytes) || totalBytes <= 0) return "—"
    var units = ["B", "KiB", "MiB", "GiB", "TiB"]
    var index = 0
    var scale = 1
    while (totalBytes / scale >= 1024 && index < units.length - 1) {
      scale *= 1024
      index++
    }
    var digits = index >= 3 ? 1 : 0
    return Commons.I18n.formatNumber(Number(used) / scale, digits) + " / " + Commons.I18n.formatNumber(totalBytes / scale, digits) + " " + units[index]
  }

  function formatRate(value) {
    return isFinite(value) && value >= 0 ? formatBytes(value) + "/s" : "—"
  }

  function formatUptime(seconds) {
    var totalMinutes = Math.floor(Number(seconds) / 60)
    if (!isFinite(totalMinutes) || totalMinutes < 0) return "—"
    var days = Math.floor(totalMinutes / 1440)
    var hours = Math.floor((totalMinutes % 1440) / 60)
    var minutes = totalMinutes % 60
    if (days > 0) return days + "d " + hours + "h"
    if (hours > 0) return hours + "h " + minutes + "m"
    return minutes + "m"
  }

  function loadText() {
    function one(v) { return v >= 0 ? Commons.I18n.formatNumber(v, 2) : "—" }
    return one(metrics.loadOne) + " / " + one(metrics.loadFive) + " / " + one(metrics.loadFifteen)
  }

  function levelColor(value, warn, crit) {
    if (!isFinite(value) || value < 0) return root.muted
    if (value >= crit) return root.urgent
    if (value >= warn) return root.warningColor
    return root.accent
  }

  function temperatureBandMeter(value) {
    if (!isFinite(value) || value < 0) return -1
    var span = temperatureCeiling - temperatureFloor
    return Math.max(0, Math.min(100, (value - temperatureFloor) * 100 / span))
  }

  function cpuDetailText() {
    if (metrics.cpuAvgMhz > 0) {
      var ghz = Commons.I18n.formatNumber(metrics.cpuAvgMhz / 1000, 2) + " GHz"
      return metrics.perCore.length > 0 ? ghz + " · " + metrics.perCore.length + "T" : ghz
    }
    return metrics.perCore.length > 0
      ? strings.tn("threads.count", metrics.perCore.length).arg(metrics.perCore.length)
      : "—"
  }

  function memoryDetailText() {
    return formatPair(metrics.memoryUsed, metrics.memoryTotal)
  }

  function headlineTemp() {
    return metrics.cpuTemperature >= 0 ? metrics.cpuTemperature : metrics.hottestPlatformTemp
  }

  function tempTileValue() {
    var t = headlineTemp()
    return t >= 0 ? Commons.I18n.formatNumber(t, 0) + "°C" : "—"
  }

  function tempTileDetail() {
    if (metrics.cpuTemperature >= 0) {
      if (metrics.cpuTemperature >= 95) return strings.t("state.hot")
      if (metrics.cpuTemperature >= 80) return strings.t("state.warm")
      return strings.t("state.normal")
    }
    if (metrics.hottestPlatformSensor && metrics.hottestPlatformSensor.value >= 0) {
      return strings.t("state.warmestPrefix").arg(metrics.hottestPlatformSensor.label)
    }
    return strings.t("state.unavailable")
  }

  function gpuTileWidth(rowWidth, spacing) {
    var count = Math.max(1, gpuTileCount)
    return (rowWidth - spacing * (count - 1)) / count
  }

  function gpuClockLabel() {
    if (!hasGpuClock) return ""
    return metrics.gpuFreqActMhz > 0
      ? (Math.round(metrics.gpuFreqActMhz) + " MHz")
      : strings.t("state.idle")
  }

  function gpuBusyDetail() {
    var parts = []
    if (metrics.gpuDriver !== "") parts.push(metrics.gpuDriver)
    if (hasGpuVram) parts.push(formatBytes(metrics.gpuVramTotal))
    else if (hasGpuClock) parts.push(gpuClockLabel())
    return parts.length > 0 ? parts.join(" · ") : "—"
  }

  function gpuInlineSummary() {
    var parts = []
    if (metrics.gpuDriver !== "") parts.push(metrics.gpuDriver)
    if (hasGpuClock) {
      parts.push(metrics.gpuFreqActMhz > 0
        ? (Math.round(metrics.gpuFreqActMhz) + " MHz")
        : strings.t("state.idle"))
    }
    return parts.join(" · ")
  }

  function gpuSecondTitle() {
    return hasGpuTemperature ? strings.t("tile.gpuTemp") : strings.t("tile.gpuClock")
  }

  function gpuSecondValue() {
    if (hasGpuTemperature) return Commons.I18n.formatNumber(metrics.gpuTemperature, 0) + "°C"
    if (hasGpuClock) return gpuClockLabel()
    return "—"
  }

  function gpuSecondDetail() {
    if (hasGpuTemperature) {
      return metrics.gpuTemperature >= 85 ? strings.t("state.warm") : strings.t("state.normal")
    }
    if (metrics.gpuFreqMaxMhz > 0) return "max " + Math.round(metrics.gpuFreqMaxMhz) + " MHz"
    return metrics.gpuDriver !== "" ? metrics.gpuDriver : "—"
  }

  function gpuSecondMeter() {
    if (hasGpuTemperature) return temperatureBandMeter(metrics.gpuTemperature)
    if (hasGpuClock && metrics.gpuFreqMaxMhz > 0) {
      return Math.max(0, Math.min(100, metrics.gpuFreqActMhz * 100 / metrics.gpuFreqMaxMhz))
    }
    return -1
  }

  function gpuSecondMeterColor() {
    if (hasGpuTemperature) return levelColor(metrics.gpuTemperature, 85, 95)
    return root.accent
  }

  function gpuVramPercent() {
    if (metrics.gpuVramTotal <= 0 || metrics.gpuVramUsed < 0) return -1
    return Math.max(0, Math.min(100, metrics.gpuVramUsed * 100 / metrics.gpuVramTotal))
  }

  function powerSummaryText() {
    var parts = []
    if (metrics.hasBattery) {
      var batPart = (metrics.batStatus === "Discharging")
        ? strings.t("power.battery").arg(Math.round(Math.max(0, metrics.batCapacity)))
        : (strings.t("power.ac") + (metrics.batCapacity >= 0 ? " " + Math.round(metrics.batCapacity) + "%" : ""))
      if ((metrics.batStatus === "Discharging" || metrics.batStatus === "Charging") && metrics.batteryWatts >= 0.2) {
        batPart += " · " + Commons.I18n.formatNumber(metrics.batteryWatts, 1) + " W"
      }
      parts.push(batPart)
    }
    if (metrics.cpuEpp !== "") parts.push(metrics.cpuEpp)
    else if (metrics.cpuGovernor !== "") parts.push(metrics.cpuGovernor)
    return parts.join(" · ")
  }

  function profileOptions() {
    var opts = []
    for (var i = 0; i < metrics.powerProfiles.length; i++) {
      var p = String(metrics.powerProfiles[i])
      var key = "power.profile." + p
      var label = strings.t(key)
      opts.push({
        value: p,
        label: label === key ? p : label
      })
    }
    return opts
  }

  function isPrimaryPlatformSensor(sensor) {
    if (!sensor) return false
    var label = String(sensor.label || "").toLowerCase()
    if (label.indexOf("nvme") >= 0 && label.indexOf("composite") >= 0) return true
    if (label.indexOf("wi-fi") >= 0) return true
    if (label.indexOf("acpi") >= 0) return true
    if (label.indexOf("core 0") >= 0) return true
    if (label.indexOf("heatpipe") >= 0 || label.indexOf("total system") >= 0) return true
    return false
  }

  function visiblePlatformSensorSpecs() {
    var all = metrics.platformSensorSpecs
    if (root.showAllPlatformSensors) return all
    var rows = []
    for (var i = 0; i < all.length; i++) {
      if (isPrimaryPlatformSensor(all[i])) rows.push(all[i])
    }
    if (rows.length === 0) return all.slice(0, 4)
    return rows
  }

  function hiddenPlatformSensorCount() {
    if (root.showAllPlatformSensors) return 0
    return Math.max(0, metrics.platformSensorSpecs.length - visiblePlatformSensorSpecs().length)
  }

  function sensorValueText(spec, val) {
    if (!spec || !isFinite(val) || val < 0) return "—"
    if (spec.kind === "power") return Commons.I18n.formatNumber(val, 1) + " W"
    return Commons.I18n.formatNumber(val, 0) + "°C"
  }

  function shortDiskName(name) {
    var text = String(name || "")
    var nvme = text.match(/^nvme(\d+)n\d+$/)
    if (nvme) return "nvme" + nvme[1]
    var mmc = text.match(/^mmcblk(\d+)$/)
    if (mmc) return "mmc" + mmc[1]
    return text
  }

  function diskLabelText() {
    var devices = metrics.diskDevices
    if (!devices || devices.length === 0) return strings.t("section.disk")
    if (devices.length === 1) return strings.t("section.disk") + " · " + shortDiskName(devices[0])
    return strings.t("section.disk") + " · " + shortDiskName(devices[0]) + " +" + (devices.length - 1)
  }

  function mountBasename(mount) {
    var segments = String(mount).split("/")
    return segments[segments.length - 1] || String(mount)
  }

  function mountLabel(mount) {
    var target = String(mount)
    var base = mountBasename(target)
    var mounts = metrics.extraFilesystems
    for (var i = 0; i < mounts.length; i++) {
      var other = String(mounts[i].mount)
      if (other !== target && mountBasename(other) === base) return target
    }
    return base
  }

  function swapRowValue() {
    var base = formatPair(metrics.swapUsed, metrics.swapTotal)
    if (metrics.zramStats && metrics.zramStats.comprBytes > 0 && metrics.zramStats.ratio > 0) {
      return base + strings.t("capacity.zramRatio").arg(Commons.I18n.formatNumber(metrics.zramStats.ratio, 1))
    }
    return base
  }

  function modeLabel() {
    return barMode === "Memory" ? "RAM" : barMode
  }

  function barLabel() {
    if (button.vertical) {
      if (barMode === "Temp") {
        var tv = headlineTemp()
        return isFinite(tv) && tv >= 0 ? String(Math.round(tv)) : "—"
      }
      if (barMode === "Power") {
        return metrics.batteryWatts >= 0 ? String(Math.round(metrics.batteryWatts)) + "W" : "AC"
      }
      var value = barMode === "CPU" ? metrics.cpuPercent
        : barMode === "Memory" ? metrics.memoryPercent
        : barMode === "GPU" ? metrics.gpuPercent
        : Math.max(metrics.cpuPercent, metrics.memoryPercent)
      return isFinite(value) && value >= 0 ? String(Math.round(value)) : "—"
    }

    if (barMode === "CPU") return "CPU " + padPercent(metrics.cpuPercent)
    if (barMode === "Memory") return "RAM " + padPercent(metrics.memoryPercent)
    if (barMode === "GPU") return "GPU " + padPercent(metrics.gpuPercent)
    if (barMode === "Temp") return "TMP " + padTempBarValue()
    if (barMode === "Power") return "PWR " + padPowerBarValue()
    if (barMode === "Both") return "C " + padPercent(metrics.cpuPercent) + " M " + padPercent(metrics.memoryPercent)
    return metrics.cpuPercent >= metrics.memoryPercent
      ? "CPU " + padPercent(metrics.cpuPercent)
      : "RAM " + padPercent(metrics.memoryPercent)
  }

  function tooltipText() {
    var safeIface = Model.neutralizeMarkup(metrics.activeInterface)
    var tempPart = headlineTemp() >= 0 ? (Math.round(headlineTemp()) + "°C") : "—"
    var lines = [
      "CPU " + percent(metrics.cpuPercent) + " · RAM " + percent(metrics.memoryPercent) + " · " + tempPart
    ]
    if (hasGpu) {
      var gpuParts = []
      if (hasGpuUsage) gpuParts.push("GPU " + percent(metrics.gpuPercent))
      if (hasGpuClock) gpuParts.push(gpuClockLabel())
      if (hasGpuTemperature) gpuParts.push(Math.round(metrics.gpuTemperature) + "°C")
      if (hasGpuVram) gpuParts.push("VRAM " + formatPair(metrics.gpuVramUsed, metrics.gpuVramTotal))
      lines.push(gpuParts.join(" · "))
    }
    if (metrics.hasBattery && metrics.batteryWatts >= 0) {
      lines.push(Model.neutralizeMarkup(metrics.batStatus) + " · " + metrics.batteryWatts.toFixed(1) + " W")
    }
    lines.push("Load " + loadText() + (safeIface !== "" ? " · " + safeIface : ""))
    lines.push("Net ↓ " + formatRate(metrics.networkDownBps) + " ↑ " + formatRate(metrics.networkUpBps))
    lines.push("Disk R " + formatRate(metrics.diskReadBps) + " · W " + formatRate(metrics.diskWriteBps))
    lines.push(strings.t("tooltip.hint"))
    return lines.join("\n")
  }

  function cycleBarMode() {
    var modes = ["Adaptive", "CPU", "Memory"]
    if (hasGpuUsage) modes.push("GPU")
    modes.push("Temp")
    if (metrics.hasBattery) modes.push("Power")
    modes.push("Both", "Icon")
    var index = modes.indexOf(barMode)
    var next = modes[(index + 1) % modes.length]
    settings = Object.assign({}, settings, { barMode: next })
    if (bar && bar.shell) bar.shell.updateEntryInline(moduleName, settings)
  }

  function launchBtop() {
    if (bar) bar.run("omarchy-launch-or-focus-tui btop")
    close()
  }

  function openMountTerminal(mountPath) {
    var path = String(mountPath || "").trim()
    if (path === "" || path.charAt(0) !== "/") return
    Quickshell.execDetached(["omarchy-launch-terminal", "--dir=" + path])
    close()
  }

  function requestTerminateProc(proc) {
    if (!proc || !isFinite(proc.pid) || proc.pid <= 1) return
    if (Model.isProtectedProcess(proc.comm)) {
      metrics.procActionError = strings.t("proc.protected")
      return
    }
    if (armedKillPid === proc.pid) {
      armedKillPid = -1
      killArmTimer.stop()
      metrics.terminateProcess(proc.pid, proc.comm)
    } else {
      armedKillPid = proc.pid
      killArmTimer.restart()
    }
  }

  function moveCursor(delta) {
    if (delta === 0) return
    selectedIndex = Math.max(0, Math.min(actionCount - 1, selectedIndex + delta))
  }

  function activateCursor() {
    if (selectedIndex === 0) cycleBarMode()
    else launchBtop()
  }

  function ensureCursorVisible(item) {
    if (!item || !scrollArea) return
    var flick = scrollArea.contentItem
    if (!flick || flick.contentY === undefined) return
    var point = item.mapToItem(flick.contentItem || flick, 0, 0)
    var top = point.y
    var bottom = top + (item.height || 0)
    var viewTop = flick.contentY
    var viewBottom = viewTop + flick.height
    var margin = Style.space(6)
    if (top < viewTop + margin) flick.contentY = Math.max(0, top - margin)
    else if (bottom > viewBottom - margin) flick.contentY = bottom + margin - flick.height
  }

  function barPressed(buttonCode) {
    if (buttonCode === Qt.RightButton) cycleBarMode()
    else if (buttonCode === Qt.MiddleButton) launchBtop()
    else toggle()
  }

  visible: true
  implicitWidth: iconOnly ? iconButton.implicitWidth : button.implicitWidth
  implicitHeight: iconOnly ? iconButton.implicitHeight : button.implicitHeight

  onOpenedChanged: {
    if (opened) {
      cursorActive = false
      selectedIndex = 0
      armedKillPid = -1
      metrics.procActionError = ""
      metrics.sample()
      Qt.callLater(function() { keyCatcher.forceActiveFocus() })
    } else {
      armedKillPid = -1
      killArmTimer.stop()
    }
  }

  Metrics {
    id: metrics
    settings: root.settings
    panelOpen: root.opened
    tooltipActive: button.tooltipHovered || iconButton.tooltipHovered
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { metrics.sample(); return "ok" }
    function cycleMode(): string { root.cycleBarMode(); return root.barMode }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    visible: !root.iconOnly
    bar: root.bar
    text: root.barLabel()
    fontSize: Style.font.caption
    horizontalMargin: 6
    active: root.warning || root.critical
    activeColor: root.critical ? root.urgent : root.warningColor
    tooltipText: root.tooltipText()
    onPressed: function(buttonCode) { root.barPressed(buttonCode) }
  }

  BarIconButton {
    id: iconButton
    anchors.fill: parent
    visible: root.iconOnly
    bar: root.bar
    text: root.heroGlyph
    active: root.warning || root.critical
    activeColor: root.critical ? root.urgent : root.warningColor
    tooltipText: root.tooltipText()
    onPressed: function(buttonCode) { root.barPressed(buttonCode) }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.iconOnly ? iconButton : button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panelColumn.implicitHeight, Style.space(860))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.moveCursor(dx !== 0 ? dx : dy)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onTextKey: function(text) {
        if (text === "r" || text === "R") metrics.sample()
        else if (text === "b" || text === "B") root.launchBtop()
        else if (text === "p" || text === "P") metrics.toggleTopProcSort()
      }

      ScrollView {
        id: scrollArea
        anchors.fill: parent
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical.policy: panelColumn.implicitHeight > height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff

        SmoothWheel { flickable: scrollArea.contentItem }

        Binding {
          target: scrollArea.contentItem
          property: "interactive"
          value: panelColumn.implicitHeight > scrollArea.height
        }

        Column {
          id: panelColumn
          width: scrollArea.availableWidth
          spacing: Style.space(9)

          PanelHero {
            width: parent.width
            title: metrics.hostname !== "" ? metrics.hostname : strings.t("title")
            meta: strings.t("meta.uptimeLoad").arg(root.formatUptime(metrics.uptimeSeconds)).arg(root.loadText())
            foreground: root.foreground
            fontFamily: root.fontFamily

            iconComponent: Component {
              PlainText {
                text: root.heroGlyph
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }

            trailingControl: Component {
              PanelActionButton {
                iconText: "󰑐"
                tooltipText: strings.t("tooltip.refresh")
                foreground: root.foreground
                hoverColor: root.accent
                fontFamily: root.fontFamily
                onClicked: metrics.sample()
              }
            }
          }

          PanelSeparator { foreground: root.foreground }

          // ---------- Headline metrics ----------
          Row {
            width: parent.width
            spacing: Style.space(12)

            StatTile {
              width: (parent.width - parent.spacing * 2) / 3
              title: strings.t("tile.cpu")
              value: root.percent(metrics.cpuPercent)
              detail: root.cpuDetailText()
              meter: metrics.cpuPercent
              meterColor: root.levelColor(metrics.cpuPercent, root.warningThreshold, root.criticalThreshold)
              alarming: metrics.cpuPercent >= root.criticalThreshold
            }

            StatTile {
              width: (parent.width - parent.spacing * 2) / 3
              title: strings.t("tile.memory")
              value: root.percent(metrics.memoryPercent)
              detail: root.memoryDetailText()
              meter: metrics.memoryPercent
              meterColor: root.levelColor(metrics.memoryPercent, root.warningThreshold, root.criticalThreshold)
              alarming: metrics.memoryPercent >= root.criticalThreshold
            }

            StatTile {
              width: (parent.width - parent.spacing * 2) / 3
              title: strings.t("tile.temp")
              value: root.tempTileValue()
              detail: root.tempTileDetail()
              meter: root.temperatureBandMeter(root.headlineTemp())
              meterColor: root.levelColor(root.headlineTemp(), 85, 95)
              alarming: root.headlineTemp() >= 95
            }
          }

          // ---------- GPU (compact inline bar for integrated GPUs; multi-column when VRAM/temp exist) ----------
          SensorRow {
            visible: root.hasGpu && !root.hasGpuTemperature && !root.hasGpuVram
            width: parent.width
            label: strings.t("tile.gpu") + (root.gpuInlineSummary() !== "" ? (" · " + root.gpuInlineSummary()) : "")
            value: root.hasGpuUsage ? root.percent(metrics.gpuPercent) : root.gpuClockLabel()
            meter: root.hasGpuUsage ? metrics.gpuPercent : -1
            meterColor: root.levelColor(metrics.gpuPercent, root.warningThreshold, root.criticalThreshold)
          }

          Row {
            width: parent.width
            spacing: Style.space(12)
            visible: root.hasGpu && (root.hasGpuTemperature || root.hasGpuVram)

            StatTile {
              visible: root.hasGpuUsage
              width: root.gpuTileWidth(parent.width, parent.spacing)
              title: strings.t("tile.gpu")
              value: root.percent(metrics.gpuPercent)
              detail: root.gpuBusyDetail()
              meter: metrics.gpuPercent
              meterColor: root.levelColor(metrics.gpuPercent, root.warningThreshold, root.criticalThreshold)
              alarming: metrics.gpuPercent >= root.criticalThreshold
            }

            StatTile {
              visible: root.hasGpuTemperature || root.hasGpuClock
              width: root.gpuTileWidth(parent.width, parent.spacing)
              title: root.gpuSecondTitle()
              value: root.gpuSecondValue()
              detail: root.gpuSecondDetail()
              meter: root.gpuSecondMeter()
              meterColor: root.gpuSecondMeterColor()
              alarming: root.hasGpuTemperature && metrics.gpuTemperature >= 95
            }

            StatTile {
              visible: root.hasGpuVram
              width: root.gpuTileWidth(parent.width, parent.spacing)
              title: strings.t("tile.vram")
              value: root.percent(root.gpuVramPercent())
              detail: root.formatPair(metrics.gpuVramUsed, metrics.gpuVramTotal)
              meter: root.gpuVramPercent()
              meterColor: root.levelColor(root.gpuVramPercent(), root.warningThreshold, root.criticalThreshold)
              alarming: root.gpuVramPercent() >= root.criticalThreshold
            }
          }

          PanelSeparator { foreground: root.foreground }

          // ---------- History Chart ----------
          Column {
            width: parent.width
            spacing: Style.space(6)

            SectionHeading {
              title: root.hasGpuUsage ? strings.t("section.historyWithGpu") : strings.t("section.history")
              value: strings.t("section.historyWindow")
            }

            Item {
              width: parent.width
              height: Style.space(66)

              Sparkline {
                anchors.fill: parent
                active: root.opened
                points: metrics.cpuHistory
                lineColor: root.accent
                fillColor: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.16)
                gridColor: root.chartGrid
                gridLevels: [0.25, 0.5, 0.75]
                fixedMaximum: 100
              }

              Sparkline {
                anchors.fill: parent
                active: root.opened
                points: metrics.memoryHistory
                lineColor: root.secondary
                fillColor: "transparent"
                dashed: true
                lineWidth: 1.2
                fixedMaximum: 100
              }

              Sparkline {
                anchors.fill: parent
                active: root.opened
                visible: root.hasGpuUsage
                points: metrics.gpuHistory
                lineColor: root.warningColor
                fillColor: "transparent"
                lineWidth: 1.2
                fixedMaximum: 100
              }

              PlainText {
                anchors.left: parent.left
                anchors.top: parent.top
                text: "100%"
                color: root.muted
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Row {
                anchors.top: parent.top
                anchors.right: parent.right
                spacing: Style.space(8)
                LegendDot { colorValue: root.accent; label: "CPU" }
                LegendDot { colorValue: root.secondary; label: "RAM" }
                LegendDot { visible: root.hasGpuUsage; colorValue: root.warningColor; label: "GPU" }
              }
            }
          }

          PanelSeparator { foreground: root.foreground }

          // ---------- Per-thread load ----------
          Column {
            width: parent.width
            spacing: Style.space(6)
            visible: metrics.perCore.length > 0

            SectionHeading {
              title: strings.t("section.cores")
              value: strings.t("section.coresSummary").arg(metrics.perCore.length).arg(root.percent(metrics.coreMaximum))
            }

            Row {
              id: coreStrip
              width: parent.width
              height: Style.space(22)
              spacing: Style.space(4)

              readonly property real cellWidth: metrics.perCore.length > 0
                ? (width - spacing * (metrics.perCore.length - 1)) / metrics.perCore.length
                : 0

              Repeater {
                model: metrics.perCore

                Rectangle {
                  id: coreCell
                  required property var modelData
                  readonly property real load: Math.max(0, Math.min(100, modelData.percent)) / 100

                  width: coreStrip.cellWidth
                  height: coreStrip.height
                  radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(3)) : 0
                  color: root.trackColor
                  clip: true

                  Rectangle {
                    width: parent.width
                    height: Math.max(Style.space(2), parent.height * coreCell.load)
                    anchors.bottom: parent.bottom
                    color: root.levelColor(coreCell.modelData.percent, root.warningThreshold, root.criticalThreshold)
                    opacity: 0.72 + 0.28 * coreCell.load

                    Behavior on height {
                      NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                    }
                  }
                }
              }
            }
          }

          // ---------- Top Processes ----------
          Column {
            width: parent.width
            spacing: Style.space(5)
            visible: metrics.showTopProcesses && metrics.topProcesses.length > 0

            PanelSeparator { foreground: root.foreground }

            Item {
              width: parent.width
              implicitHeight: Math.max(topHeading.implicitHeight, sortToggle.implicitHeight)

              PanelSectionHeader {
                id: topHeading
                text: strings.t("section.topConsumers")
                foreground: root.foreground
                fontFamily: root.fontFamily
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
              }

              PlainText {
                id: sortToggle
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: metrics.topProcSort === "cpu" ? strings.t("section.topCpu") : strings.t("section.topMem")
                color: sortMouse.containsMouse ? root.foreground : root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true

                MouseArea {
                  id: sortMouse
                  anchors.fill: parent
                  anchors.margins: -Style.space(4)
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: metrics.toggleTopProcSort()
                }
              }
            }

            Repeater {
              model: metrics.topProcesses

              Item {
                id: procRow
                required property var modelData
                readonly property bool isArmed: root.armedKillPid === modelData.pid
                readonly property bool isProtected: Model.isProtectedProcess(modelData.comm)

                width: parent.width
                height: Style.space(22)

                PlainText {
                  anchors.left: parent.left
                  anchors.right: procMeta.left
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  text: procRow.modelData.comm
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }

                Row {
                  id: procMeta
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(8)

                  PlainText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Commons.I18n.formatNumber(procRow.modelData.cpuPercent, 1) + "%"
                    color: procRow.modelData.cpuPercent >= 60 ? root.warningColor : root.muted
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  PlainText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.formatBytes(procRow.modelData.rssBytes)
                    color: root.muted
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    width: Style.space(58)
                    horizontalAlignment: Text.AlignRight
                  }

                  Item {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(20)
                    height: Style.space(20)

                    PanelActionButton {
                      visible: !procRow.isProtected
                      anchors.fill: parent
                      size: Style.space(20)
                      fontSize: Style.font.caption
                      iconText: procRow.isArmed ? "!" : "󰅖"
                      tooltipText: procRow.isArmed ? strings.t("proc.confirm") : strings.t("proc.term")
                      foreground: procRow.isArmed ? root.urgent : root.muted
                      hoverColor: root.urgent
                      fontFamily: root.fontFamily
                      onClicked: root.requestTerminateProc(procRow.modelData)
                    }
                  }
                }
              }
            }

            PlainText {
              visible: metrics.procActionError !== ""
              width: parent.width
              text: metrics.procActionError
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          // ---------- Power & Profile ----------
          Column {
            width: parent.width
            spacing: Style.space(6)
            visible: root.hasPowerSection

            PanelSeparator { foreground: root.foreground }

            SectionHeading {
              title: strings.t("section.power")
              value: root.powerSummaryText()
            }

            Row {
              id: profileButtonsRow
              visible: metrics.powerProfiles.length > 0
              width: parent.width
              spacing: Style.space(6)

              readonly property real cellWidth: metrics.powerProfiles.length > 0
                ? (width - spacing * (metrics.powerProfiles.length - 1)) / metrics.powerProfiles.length
                : 0

              Repeater {
                model: root.profileOptions()

                Button {
                  required property var modelData
                  width: profileButtonsRow.cellWidth
                  text: modelData.label
                  fontSize: Style.font.caption
                  foreground: root.foreground
                  accent: root.accent
                  fontFamily: root.fontFamily
                  horizontalPadding: Style.space(6)
                  verticalPadding: Style.space(5)
                  bordered: true
                  active: metrics.activePowerProfile === modelData.value
                  onClicked: metrics.setPowerProfile(modelData.value)
                }
              }
            }
          }

          // ---------- Hardware Sensors ----------
          Column {
            width: parent.width
            spacing: Style.space(6)
            visible: metrics.hasPlatformSensors || metrics.fans.length > 0

            PanelSeparator { foreground: root.foreground }

            SectionHeading {
              title: strings.t("section.sensors")
              value: metrics.hottestPlatformTemp >= 0
                ? strings.t("sensors.peak").arg(Commons.I18n.formatNumber(metrics.hottestPlatformTemp, 0) + "°C")
                : ""
            }

            Repeater {
              model: root.visiblePlatformSensorSpecs()

              SensorRow {
                required property var modelData
                readonly property real liveVal: metrics.sensorValueAt(modelData.index)
                label: modelData.label
                value: root.sensorValueText(modelData, liveVal)
                meter: modelData.kind === "temp" ? root.temperatureBandMeter(liveVal) : -1
                meterColor: root.levelColor(liveVal, 85, 95)
              }
            }

            Repeater {
              model: metrics.fans

              SensorRow {
                required property var modelData
                label: modelData.label
                value: modelData.rpm >= 0 ? (Math.round(modelData.rpm) + " RPM") : "—"
                meter: -1
              }
            }

            Button {
              visible: root.hiddenPlatformSensorCount() > 0 || root.showAllPlatformSensors
              width: parent.width
              text: root.showAllPlatformSensors
                ? strings.t("sensors.showFewer")
                : strings.tn("sensors.showMore", root.hiddenPlatformSensorCount()).arg(root.hiddenPlatformSensorCount())
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.showAllPlatformSensors = !root.showAllPlatformSensors
            }
          }

          PanelSeparator { foreground: root.foreground }

          // ---------- Throughput ----------
          Column {
            width: parent.width
            spacing: Style.space(8)

            ActivityColumn {
              width: parent.width
              title: metrics.activeInterface !== ""
                ? strings.t("section.net") + " · " + metrics.activeInterface
                : strings.t("section.net")
              downValue: metrics.networkDownBps
              upValue: metrics.networkUpBps
              downPoints: metrics.networkDownHistory
              upPoints: metrics.networkUpHistory
              peak: metrics.networkPeak
            }

            Item {
              width: parent.width
              implicitHeight: Math.max(diskName.implicitHeight, diskRates.implicitHeight)

              PanelSectionHeader {
                id: diskName
                text: root.diskLabelText()
                foreground: root.foreground
                fontFamily: root.fontFamily
                elide: Text.ElideRight
                anchors.left: parent.left
                anchors.right: diskRates.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
              }

              Row {
                id: diskRates
                spacing: Style.space(14)
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter

                RateLabel { glyph: "W"; glyphColor: root.accent; value: metrics.diskWriteBps }
                RateLabel { glyph: "R"; glyphColor: root.secondary; value: metrics.diskReadBps }
              }
            }
          }

          PanelSeparator { foreground: root.foreground }

          // ---------- Capacity ----------
          Column {
            width: parent.width
            spacing: Style.space(6)

            SectionHeading { title: strings.t("section.capacity") }

            CapacityRow {
              label: strings.t("capacity.root")
              value: root.formatPair(metrics.filesystemUsed, metrics.filesystemTotal)
              percentValue: metrics.filesystemPercent
              clickable: true
              onClicked: root.openMountTerminal("/")
            }

            CapacityRow {
              visible: metrics.swapTotal > 0
              label: strings.t("capacity.swap") + (metrics.zramStats ? " (zram)" : "")
              value: root.swapRowValue()
              percentValue: metrics.swapPercent
            }

            Repeater {
              model: metrics.extraFilesystems

              CapacityRow {
                required property var modelData
                label: root.mountLabel(modelData.mount)
                value: root.formatPair(modelData.used, modelData.total)
                percentValue: modelData.percent
                clickable: true
                onClicked: root.openMountTerminal(modelData.mount)
              }
            }
          }

          PanelSeparator { foreground: root.foreground }

          // ---------- Actions ----------
          Row {
            width: parent.width
            spacing: Style.space(8)

            ActionButton {
              width: (parent.width - parent.spacing) / 2
              index: 0
              iconText: "󰑖"
              text: strings.t("action.barMode").arg(root.modeLabel())
              tooltipText: strings.t("action.barModeTooltip")
              onClicked: root.cycleBarMode()
            }

            ActionButton {
              width: (parent.width - parent.spacing) / 2
              index: 1
              iconText: "󰆍"
              text: strings.t("action.openBtop")
              tooltipText: strings.t("action.openBtopTooltip")
              onClicked: root.launchBtop()
            }
          }
        }
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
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
      width: Math.min(implicitWidth, parent.width * 0.65)
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      horizontalAlignment: Text.AlignRight
    }
  }

  component Meter: Rectangle {
    id: meter
    property real value: -1
    property real maximum: 100
    property color fillColor: root.accent

    height: Style.space(3)
    radius: height / 2
    color: root.trackColor

    Rectangle {
      width: meter.width * Math.max(0, Math.min(1, meter.value / meter.maximum))
      height: meter.height
      radius: meter.radius
      color: meter.fillColor

      Behavior on width {
        NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
      }
    }
  }

  component StatTile: Item {
    id: tile
    property string title: ""
    property string value: "—"
    property string detail: ""
    property real meter: -1
    property color meterColor: root.accent
    property bool alarming: false

    implicitHeight: tileCol.implicitHeight + Style.space(2)
    height: implicitHeight

    Column {
      id: tileCol
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      spacing: Style.space(3)

      PlainText {
        text: tile.title
        color: root.muted
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: 1
      }

      PlainText {
        text: tile.value
        color: tile.alarming ? root.urgent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
      }

      Meter {
        width: parent.width
        value: tile.meter
        fillColor: tile.meterColor
      }

      PlainText {
        width: parent.width
        text: tile.detail
        color: root.muted
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }
  }

  component LegendDot: Row {
    property color colorValue: "white"
    property string label: ""
    spacing: Style.space(4)

    Rectangle {
      width: Style.space(6)
      height: width
      radius: width / 2
      color: parent.colorValue
      anchors.verticalCenter: parent.verticalCenter
    }

    PlainText {
      text: parent.label
      color: root.muted
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      anchors.verticalCenter: parent.verticalCenter
    }
  }

  component ActivityColumn: Column {
    id: activity
    property string title: ""
    property real downValue: -1
    property real upValue: -1
    property var downPoints: []
    property var upPoints: []
    property real peak: 0

    spacing: Style.space(4)

    SectionHeading {
      title: activity.title
      value: activity.peak > 0 ? "±" + root.formatRate(activity.peak) : ""
    }

    Item {
      width: parent.width
      implicitHeight: Math.max(upRate.implicitHeight, downRate.implicitHeight)

      RateLabel {
        id: upRate
        anchors.left: parent.left
        glyph: "↑"
        glyphColor: root.accent
        value: activity.upValue
      }

      RateLabel {
        id: downRate
        anchors.right: parent.right
        glyph: "↓"
        glyphColor: root.secondary
        value: activity.downValue
      }
    }

    Sparkline {
      width: parent.width
      height: Style.space(34)
      active: root.opened
      points: activity.upPoints
      mirrorPoints: activity.downPoints
      lineColor: root.accent
      mirrorLineColor: root.secondary
      gridColor: root.chartGrid
      fixedMaximum: activity.peak
    }
  }

  component RateLabel: Row {
    id: rate
    property string glyph: ""
    property color glyphColor: root.accent
    property real value: -1
    spacing: Style.space(4)

    PlainText {
      text: rate.glyph
      color: rate.glyphColor
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }

    PlainText {
      text: root.formatRate(rate.value)
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  component SensorRow: Column {
    id: sensorRow
    property string label: ""
    property string value: "—"
    property real meter: -1
    property color meterColor: root.accent

    width: parent ? parent.width : 0
    spacing: Style.space(3)

    Item {
      width: parent.width
      implicitHeight: Math.max(sensorLabel.implicitHeight, sensorValue.implicitHeight)

      PlainText {
        id: sensorLabel
        text: sensorRow.label
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        anchors.left: parent.left
        anchors.right: sensorValue.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
      }

      PlainText {
        id: sensorValue
        text: sensorRow.value
        color: root.muted
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
      }
    }

    Meter {
      width: parent.width
      visible: sensorRow.meter >= 0
      value: sensorRow.meter
      fillColor: sensorRow.meterColor
    }
  }

  component CapacityRow: Column {
    id: capacity
    property string label: ""
    property string value: "—"
    property real percentValue: -1
    property bool clickable: false
    signal clicked()

    width: parent ? parent.width : 0
    spacing: Style.space(3)

    Item {
      width: parent.width
      implicitHeight: Math.max(capacityLabel.implicitHeight, capacityValue.implicitHeight)

      Rectangle {
        anchors.fill: parent
        anchors.margins: -2
        radius: Style.cornerRadius
        color: root.trackColor
        visible: capacity.clickable && capMouse.containsMouse
      }

      PlainText {
        id: capacityLabel
        text: capacity.label
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        anchors.left: parent.left
        anchors.right: capacityValue.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
      }

      PlainText {
        id: capacityValue
        text: capacity.value
        color: root.muted
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
      }

      MouseArea {
        id: capMouse
        anchors.fill: parent
        enabled: capacity.clickable
        hoverEnabled: capacity.clickable
        cursorShape: capacity.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: capacity.clicked()
      }
    }

    Meter {
      width: parent.width
      value: capacity.percentValue
      fillColor: root.levelColor(capacity.percentValue, root.warningThreshold, root.criticalThreshold)
    }
  }

  component ActionButton: Button {
    id: actionButton
    property int index: -1

    bordered: true
    foreground: root.foreground
    fontFamily: root.fontFamily
    fontSize: Style.font.bodySmall
    iconSize: Style.font.icon
    hasCursor: root.cursorActive && root.selectedIndex === actionButton.index
    onHasCursorChanged: if (hasCursor) root.ensureCursorVisible(actionButton)
    onHovered: function(isHovered) {
      if (!isHovered) return
      root.cursorActive = true
      root.selectedIndex = actionButton.index
    }
  }
}
