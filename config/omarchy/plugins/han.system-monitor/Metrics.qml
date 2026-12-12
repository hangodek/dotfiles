import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

Item {
  id: root

  property var settings: ({})
  property bool panelOpen: false
  property bool tooltipActive: false

  readonly property string pluginDir: {
    var url = String(Qt.resolvedUrl("."))
    if (url.indexOf("file://") === 0) return decodeURIComponent(url.slice(7)).replace(/\/$/, "")
    return url.replace(/\/$/, "")
  }
  readonly property int closedRefreshMs: Math.max(2000, Number(settings.closedRefreshSec || 5) * 1000)
  readonly property int openRefreshMs: Math.max(1000, Number(settings.openRefreshSec || 2) * 1000)
  readonly property string configuredInterface: String(settings.networkInterface || "").trim()
  readonly property string activeInterface: configuredInterface !== "" ? configuredInterface : autoInterface
  readonly property string barMode: String(settings.barMode || "Adaptive")
  readonly property bool showTopProcesses: settings.showTopProcesses !== false
  readonly property int historyWindowMs: 120000

  // ---- Core Metrics ----
  property real cpuPercent: -1
  property var perCore: []
  property real memoryPercent: -1
  property double memoryUsed: 0
  property double memoryTotal: 0
  property real swapPercent: -1
  property double swapUsed: 0
  property double swapTotal: 0
  property real loadOne: -1
  property real loadFive: -1
  property real loadFifteen: -1
  property double uptimeSeconds: 0
  property real cpuTemperature: -1

  // ---- CPU Clock & Governor ----
  property var cpufreqCurPaths: []
  property var cpufreqValuesKhz: []
  property var _cpufreqBuf: []
  property bool _cpufreqDirty: false
  property string cpufreqMaxPath: ""
  property string cpufreqGovPath: ""
  property string cpufreqEppPath: ""
  property real cpuMaxMhz: -1
  property string cpuGovernor: ""
  property string cpuEpp: ""

  readonly property real cpuAvgMhz: {
    var sum = 0
    var count = 0
    for (var i = 0; i < cpufreqValuesKhz.length; i++) {
      var khz = Number(cpufreqValuesKhz[i])
      if (isFinite(khz) && khz > 0) {
        sum += khz / 1000
        count++
      }
    }
    return count > 0 ? (sum / count) : -1
  }

  // ---- ZRAM ----
  property string zramMmStatPath: ""
  property string zramDisksizePath: ""
  property string zramDisksizeRaw: ""
  property var zramStats: null

  // ---- GPU (amdgpu, Intel xe/i915, nouveau) ----
  property string gpuDriver: ""
  property string gpuBusyPath: ""
  property string gpuIdleMsPath: ""
  property string gpuFreqActPath: ""
  property string gpuFreqMaxPath: ""
  property string gpuTempPath: ""
  property string gpuVramUsedPath: ""
  property string gpuVramTotalPath: ""
  property real gpuPercent: -1
  property real gpuFreqActMhz: -1
  property real gpuFreqMaxMhz: -1
  property real gpuTemperature: -1
  property double gpuVramUsed: -1
  property double gpuVramTotal: -1
  property var gpuIdleSnapshot: null

  // ---- Power & Profile ----
  property string batStatusPath: ""
  property string batCapacityPath: ""
  property string batPowerPath: ""
  property string batVoltagePath: ""
  property string batCurrentPath: ""
  property string acOnlinePath: ""
  property string batStatus: ""
  property real batCapacity: -1
  property string batPowerRaw: ""
  property string batVoltageRaw: ""
  property string batCurrentRaw: ""
  property bool acOnline: true
  property var powerProfiles: []
  property string activePowerProfile: ""

  readonly property real batteryWatts: Model.parseBatteryWatts(batPowerRaw, batVoltageRaw, batCurrentRaw)
  readonly property bool hasBattery: batStatusPath !== ""

  // ---- Network, Disk, Filesystems ----
  property real networkDownBps: -1
  property real networkUpBps: -1
  property real diskReadBps: -1
  property real diskWriteBps: -1
  property real filesystemPercent: -1
  property double filesystemUsed: 0
  property double filesystemTotal: 0
  property var extraFilesystems: []
  property string hostname: ""
  property string autoInterface: ""
  property string cpuTempPath: ""
  property var diskDevices: []
  property double lastFilesystemRefreshMs: 0

  // ---- Hardware Sensors & Fans ----
  property var platformSensorSpecs: []
  property var platformSensorValues: []
  property var _sensorValBuf: []
  property bool _sensorValDirty: false
  property int _routeSampleTick: 0

  readonly property bool hasPlatformSensors: platformSensorSpecs.length > 0

  readonly property real hottestPlatformTemp: {
    var hottest = -1
    for (var i = 0; i < platformSensorSpecs.length; i++) {
      if (platformSensorSpecs[i].kind !== "temp") continue
      var v = platformSensorValues[i]
      if (v !== undefined && v > hottest) hottest = v
    }
    return hottest
  }

  readonly property var hottestPlatformSensor: {
    var best = null
    for (var i = 0; i < platformSensorSpecs.length; i++) {
      if (platformSensorSpecs[i].kind !== "temp") continue
      var v = platformSensorValues[i]
      if (v === undefined || v < 0) continue
      if (!best || v > best.value) best = { label: platformSensorSpecs[i].label, value: v }
    }
    return best
  }

  function sensorValueAt(index) {
    var v = platformSensorValues[index]
    return v === undefined ? -1 : v
  }

  property var fanSpecs: []
  property var fanValues: []
  readonly property var fans: {
    var rows = []
    for (var i = 0; i < fanSpecs.length; i++) {
      rows.push({
        index: fanSpecs[i].index,
        label: fanSpecs[i].label,
        rpm: fanValues[i] === undefined ? -1 : fanValues[i]
      })
    }
    return rows
  }

  // ---- Top Processes ----
  property string topProcSort: "cpu"
  property var topProcesses: []
  property string procActionError: ""

  // ---- Sparkline History ----
  property var cpuHistory: []
  property var memoryHistory: []
  property var gpuHistory: []
  property var networkDownHistory: []
  property var networkUpHistory: []
  readonly property real networkPeak: Math.max(Model.peakValue(networkDownHistory), Model.peakValue(networkUpHistory))
  readonly property real coreMaximum: Model.maximumPercent(perCore)

  property var cpuSnapshot: ({})
  property var networkSnapshot: null
  property var diskSnapshot: null

  function appendHistory(current, timestamp, value) {
    if (!isFinite(value) || value < 0) return current
    var cutoff = timestamp - historyWindowMs
    var startIdx = 0
    while (startIdx < current.length && current[startIdx].time < cutoff) startIdx++
    var minStart = Math.max(startIdx, current.length - 129)
    var next = minStart > 0 ? current.slice(minStart) : current.slice()
    next.push({ time: timestamp, value: value })
    return next
  }

  function updateSensorValue(index, raw) {
    var spec = platformSensorSpecs[index]
    var value = spec ? Model.parseSensorValue(raw, spec.kind) : -1
    if (_sensorValBuf.length !== platformSensorSpecs.length) {
      _sensorValBuf = platformSensorValues.slice()
    }
    if (_sensorValBuf[index] === value) return
    _sensorValBuf[index] = value
    _sensorValDirty = true
    if (!sensorFlushTimer.running) sensorFlushTimer.start()
  }

  function updateCpufreqValue(index, raw) {
    var value = Model.parseMhzValue(raw)
    if (_cpufreqBuf.length !== cpufreqCurPaths.length) {
      _cpufreqBuf = cpufreqValuesKhz.slice()
    }
    if (_cpufreqBuf[index] === value) return
    _cpufreqBuf[index] = value
    _cpufreqDirty = true
    if (!cpufreqFlushTimer.running) cpufreqFlushTimer.start()
  }

  function updateFanValue(pos, raw) {
    var text = String(raw === undefined || raw === null ? "" : raw).trim()
    var value = /^[0-9]+$/.test(text) ? Number(text) : -1
    if (fanValues[pos] === value) return
    var next = fanValues.slice()
    next[pos] = value
    fanValues = next
  }

  function sample() {
    statFile.reload()
    memoryFile.reload()
    networkFile.reload()
    if (panelOpen || tooltipActive) {
      diskFile.reload()
      loadFile.reload()
      uptimeFile.reload()
    }
    if (cpuTempPath !== "") temperatureFile.reload()
    if (gpuBusyPath !== "") gpuBusyFile.reload()
    if (gpuIdleMsPath !== "") gpuIdleMsFile.reload()
    if (gpuTempPath !== "" && (panelOpen || tooltipActive)) gpuTemperatureFile.reload()

    if (panelOpen || tooltipActive || (_routeSampleTick % 6) === 0) {
      routeFile.reload()
    }
    _routeSampleTick++

    // Secondary telemetry is refreshed when the panel is open or Power mode needs it.
    if (panelOpen || barMode === "Power") {
      if (batStatusPath !== "") batStatusFile.reload()
      if (batPowerPath !== "") {
        batPowerFile.reload()
      } else {
        if (batVoltagePath !== "") batVoltageFile.reload()
        if (batCurrentPath !== "") batCurrentFile.reload()
      }
      if (acOnlinePath !== "") acOnlineFile.reload()
    }

    if (panelOpen) {
      if (gpuFreqActPath !== "") gpuFreqActFile.reload()
      if (gpuVramUsedPath !== "") gpuVramUsedFile.reload()
      if (batCapacityPath !== "") batCapacityFile.reload()
      if (zramMmStatPath !== "") zramMmStatFile.reload()
      if (cpufreqGovPath !== "") cpufreqGovFile.reload()
      if (cpufreqEppPath !== "") cpufreqEppFile.reload()

      for (var c = 0; c < cpufreqViews.count; c++) {
        var cfv = cpufreqViews.objectAt(c)
        if (cfv) cfv.sample()
      }
      for (var i = 0; i < sensorFileViews.count; i++) {
        var sf = sensorFileViews.objectAt(i)
        if (sf) sf.sample()
      }
      for (var f = 0; f < fanFileViews.count; f++) {
        var ff = fanFileViews.objectAt(f)
        if (ff) ff.sample()
      }

      if (showTopProcesses && !topProcsProc.running) {
        topProcsProc.command = ["bash", root.pluginDir + "/top-procs.sh", root.topProcSort, "5"]
        topProcsProc.running = true
      }

      var now = Date.now()
      if (!filesystemProc.running && now - lastFilesystemRefreshMs >= 30000) {
        lastFilesystemRefreshMs = now
        filesystemProc.running = true
      }
    }
  }

  function refreshTopProcesses() {
    if (!showTopProcesses) {
      topProcesses = []
      return
    }
    if (!topProcsProc.running) {
      topProcsProc.command = ["bash", root.pluginDir + "/top-procs.sh", root.topProcSort, "5"]
      topProcsProc.running = true
    }
  }

  function toggleTopProcSort() {
    topProcSort = (topProcSort === "cpu") ? "mem" : "cpu"
    refreshTopProcesses()
  }

  function terminateProcess(pid, comm) {
    var safePid = parseInt(pid, 10)
    if (!isFinite(safePid) || safePid <= 1) return
    if (Model.isProtectedProcess(comm)) {
      procActionError = "Refusing to signal protected system process"
      return
    }
    if (killProc.running) return
    procActionError = ""
    killProc.command = ["kill", "-TERM", String(safePid)]
    killProc.running = true
  }

  function setPowerProfile(profile) {
    if (!profile || powerSetProc.running) return
    activePowerProfile = profile
    var powerSource = (batStatus === "Discharging") ? "battery" : "ac"
    powerSetProc.command = ["omarchy-powerprofiles-set", powerSource, String(profile)]
    powerSetProc.running = true
  }

  function handleCpu(raw) {
    var parsed = Model.parseCpu(raw, cpuSnapshot, root.panelOpen)
    cpuSnapshot = parsed.snapshot
    if (root.panelOpen && parsed.cores.length > 0) perCore = parsed.cores
    if (parsed.overall < 0) return
    cpuPercent = parsed.overall
    var now = Date.now()
    cpuHistory = appendHistory(cpuHistory, now, cpuPercent)
  }

  function handleMemory(raw) {
    var parsed = Model.parseMemory(raw)
    memoryPercent = parsed.percent
    memoryUsed = parsed.used
    memoryTotal = parsed.total
    swapPercent = parsed.swapPercent
    swapUsed = parsed.swapUsed
    swapTotal = parsed.swapTotal
    memoryHistory = appendHistory(memoryHistory, Date.now(), memoryPercent)
  }

  function handleLoad(raw) {
    var parsed = Model.parseLoad(raw)
    loadOne = parsed.one
    loadFive = parsed.five
    loadFifteen = parsed.fifteen
  }

  function handleNetwork(raw) {
    var current = Model.parseNetwork(raw, activeInterface)
    var now = Date.now()
    if (!current) {
      networkSnapshot = null
      networkDownBps = -1
      networkUpBps = -1
      return
    }

    if (networkSnapshot && networkSnapshot.interfaceName === activeInterface) {
      var elapsed = (now - networkSnapshot.time) / 1000
      var rxDelta = current.rx - networkSnapshot.rx
      var txDelta = current.tx - networkSnapshot.tx
      if (elapsed > 0 && elapsed < 30 && rxDelta >= 0 && txDelta >= 0) {
        networkDownBps = rxDelta / elapsed
        networkUpBps = txDelta / elapsed
        networkDownHistory = appendHistory(networkDownHistory, now, networkDownBps)
        networkUpHistory = appendHistory(networkUpHistory, now, networkUpBps)
      }
    }
    networkSnapshot = { interfaceName: activeInterface, rx: current.rx, tx: current.tx, time: now }
  }

  function handleDisk(raw) {
    var current = Model.parseDisk(raw, diskDevices)
    var now = Date.now()
    if (!current) {
      diskSnapshot = null
      diskReadBps = -1
      diskWriteBps = -1
      return
    }

    if (diskSnapshot) {
      var elapsed = (now - diskSnapshot.time) / 1000
      var readDelta = current.readBytes - diskSnapshot.readBytes
      var writeDelta = current.writeBytes - diskSnapshot.writeBytes
      if (elapsed > 0 && elapsed < 30 && readDelta >= 0 && writeDelta >= 0) {
        diskReadBps = readDelta / elapsed
        diskWriteBps = writeDelta / elapsed
      }
    }
    diskSnapshot = { readBytes: current.readBytes, writeBytes: current.writeBytes, time: now }
  }

  onActiveInterfaceChanged: {
    networkSnapshot = null
    networkDownBps = -1
    networkUpBps = -1
    networkDownHistory = []
    networkUpHistory = []
  }

  onPanelOpenChanged: {
    sampleTimer.restart()
    sample()
    if (panelOpen) {
      if (perCore.length === 0) quickCoreTimer.restart()
      if (!powerListProc.running) powerListProc.running = true
    } else {
      quickCoreTimer.stop()
      perCore = []
    }
  }

  onTooltipActiveChanged: {
    if (tooltipActive && !panelOpen) {
      loadFile.reload()
      uptimeFile.reload()
    }
  }

  Timer {
    id: quickCoreTimer
    interval: 250
    repeat: false
    onTriggered: if (root.panelOpen) statFile.reload()
  }

  Timer {
    id: sensorFlushTimer
    interval: 25
    repeat: false
    onTriggered: {
      if (root._sensorValDirty) {
        root._sensorValDirty = false
        root.platformSensorValues = root._sensorValBuf.slice()
      }
    }
  }

  Timer {
    id: cpufreqFlushTimer
    interval: 25
    repeat: false
    onTriggered: {
      if (root._cpufreqDirty) {
        root._cpufreqDirty = false
        root.cpufreqValuesKhz = root._cpufreqBuf.slice()
      }
    }
  }

  Timer {
    id: sampleTimer
    interval: root.panelOpen ? root.openRefreshMs : root.closedRefreshMs
    repeat: true
    running: true
    onTriggered: root.sample()
  }

  Instantiator {
    id: sensorFileViews
    model: root.platformSensorSpecs

    delegate: Item {
      id: sensorDelegate
      required property var modelData
      function sample() { sensorFile.reload() }

      FileView {
        id: sensorFile
        path: sensorDelegate.modelData.path
        watchChanges: false
        printErrors: false
        onLoaded: root.updateSensorValue(sensorDelegate.modelData.index, text())
        onLoadFailed: root.updateSensorValue(sensorDelegate.modelData.index, "")
      }
    }
  }

  Instantiator {
    id: cpufreqViews
    model: root.cpufreqCurPaths

    delegate: Item {
      id: cfDelegate
      required property var modelData
      required property int index
      function sample() { cfFile.reload() }

      FileView {
        id: cfFile
        path: String(cfDelegate.modelData)
        watchChanges: false
        printErrors: false
        onLoaded: root.updateCpufreqValue(cfDelegate.index, text())
        onLoadFailed: root.updateCpufreqValue(cfDelegate.index, "")
      }
    }
  }

  Instantiator {
    id: fanFileViews
    model: root.fanSpecs

    delegate: Item {
      id: fanDelegate
      required property var modelData
      function sample() { fanInputFile.reload() }

      FileView {
        id: fanInputFile
        path: fanDelegate.modelData.path
        watchChanges: false
        printErrors: false
        onLoaded: root.updateFanValue(fanDelegate.modelData.pos, text())
        onLoadFailed: root.updateFanValue(fanDelegate.modelData.pos, "")
      }
    }
  }

  FileView { id: statFile; path: "/proc/stat"; watchChanges: false; printErrors: false; onLoaded: root.handleCpu(text()) }
  FileView { id: memoryFile; path: "/proc/meminfo"; watchChanges: false; printErrors: false; onLoaded: root.handleMemory(text()) }
  FileView { id: loadFile; path: "/proc/loadavg"; watchChanges: false; printErrors: false; onLoaded: root.handleLoad(text()) }
  FileView { id: uptimeFile; path: "/proc/uptime"; watchChanges: false; printErrors: false; onLoaded: root.uptimeSeconds = Model.parseUptime(text()) }
  FileView { id: routeFile; path: "/proc/net/route"; watchChanges: false; printErrors: false; onLoaded: if (root.configuredInterface === "") root.autoInterface = Model.parseDefaultInterface(text()) }
  FileView { id: networkFile; path: "/proc/net/dev"; watchChanges: false; printErrors: false; onLoaded: root.handleNetwork(text()) }
  FileView { id: diskFile; path: "/proc/diskstats"; watchChanges: false; printErrors: false; onLoaded: root.handleDisk(text()) }

  FileView {
    id: temperatureFile
    path: root.cpuTempPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var value = Number(String(text()).trim()) / 1000
      root.cpuTemperature = isFinite(value) && value > 0 ? value : -1
    }
    onLoadFailed: root.cpuTemperature = -1
  }

  FileView {
    id: gpuBusyFile
    path: root.gpuBusyPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      root.gpuPercent = Model.parseGpuPercent(text())
      if (root.gpuPercent >= 0) root.gpuHistory = root.appendHistory(root.gpuHistory, Date.now(), root.gpuPercent)
    }
    onLoadFailed: root.gpuPercent = -1
  }

  FileView {
    id: gpuIdleMsFile
    path: root.gpuIdleMsPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      if (root.gpuBusyPath !== "") return
      var now = Date.now()
      var res = Model.computeIdleResidencyBusy(text(), root.gpuIdleSnapshot, now)
      root.gpuIdleSnapshot = res.snapshot
      if (res.busyPercent >= 0) {
        root.gpuPercent = res.busyPercent
        root.gpuHistory = root.appendHistory(root.gpuHistory, now, root.gpuPercent)
      }
    }
  }

  FileView {
    id: gpuFreqActFile
    path: root.gpuFreqActPath
    watchChanges: false
    printErrors: false
    onLoaded: root.gpuFreqActMhz = Model.parseMhzValue(text())
    onLoadFailed: root.gpuFreqActMhz = -1
  }

  FileView {
    id: gpuFreqMaxFile
    path: root.gpuFreqMaxPath
    watchChanges: false
    printErrors: false
    onLoaded: root.gpuFreqMaxMhz = Model.parseMhzValue(text())
    onLoadFailed: root.gpuFreqMaxMhz = -1
  }

  FileView {
    id: gpuTemperatureFile
    path: root.gpuTempPath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var value = Number(String(text()).trim()) / 1000
      root.gpuTemperature = isFinite(value) && value > 0 ? value : -1
    }
    onLoadFailed: root.gpuTemperature = -1
  }

  FileView { id: gpuVramUsedFile; path: root.gpuVramUsedPath; watchChanges: false; printErrors: false; onLoaded: root.gpuVramUsed = Model.parseByteCount(text()); onLoadFailed: root.gpuVramUsed = -1 }
  FileView { id: gpuVramTotalFile; path: root.gpuVramTotalPath; watchChanges: false; printErrors: false; onLoaded: root.gpuVramTotal = Model.parseByteCount(text()); onLoadFailed: root.gpuVramTotal = -1 }

  FileView { id: zramDisksizeFile; path: root.zramDisksizePath; watchChanges: false; printErrors: false; onLoaded: root.zramDisksizeRaw = String(text()) }
  FileView { id: zramMmStatFile; path: root.zramMmStatPath; watchChanges: false; printErrors: false; onLoaded: root.zramStats = Model.parseZramMmStat(text(), root.zramDisksizeRaw) }

  FileView { id: cpufreqMaxFile; path: root.cpufreqMaxPath; watchChanges: false; printErrors: false; onLoaded: root.cpuMaxMhz = Model.parseMhzValue(text()) / 1000 }
  FileView { id: cpufreqGovFile; path: root.cpufreqGovPath; watchChanges: false; printErrors: false; onLoaded: root.cpuGovernor = Model.sanitizeLabel(text(), 24) }
  FileView { id: cpufreqEppFile; path: root.cpufreqEppPath; watchChanges: false; printErrors: false; onLoaded: root.cpuEpp = Model.sanitizeLabel(text(), 24) }

  FileView { id: batStatusFile; path: root.batStatusPath; watchChanges: false; printErrors: false; onLoaded: root.batStatus = Model.sanitizeLabel(text(), 24) }
  FileView { id: batCapacityFile; path: root.batCapacityPath; watchChanges: false; printErrors: false; onLoaded: root.batCapacity = Model.parseGpuPercent(text()) }
  FileView { id: batPowerFile; path: root.batPowerPath; watchChanges: false; printErrors: false; onLoaded: root.batPowerRaw = String(text()) }
  FileView { id: batVoltageFile; path: root.batVoltagePath; watchChanges: false; printErrors: false; onLoaded: root.batVoltageRaw = String(text()) }
  FileView { id: batCurrentFile; path: root.batCurrentPath; watchChanges: false; printErrors: false; onLoaded: root.batCurrentRaw = String(text()) }
  FileView { id: acOnlineFile; path: root.acOnlinePath; watchChanges: false; printErrors: false; onLoaded: root.acOnline = String(text()).trim() === "1" }

  FileView {
    path: "/etc/hostname"
    watchChanges: true
    printErrors: false
    onLoaded: root.hostname = Model.sanitizeLabel(text(), 48)
    onFileChanged: reload()
  }

  Process {
    id: discoveryProc
    command: ["bash", root.pluginDir + "/discover-sensors.sh"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var discovered = Model.parseDiscovery(text)
        root.cpuTempPath = discovered.cpuTempPath
        root.gpuDriver = discovered.gpuDriver
        root.gpuBusyPath = discovered.gpuBusyPath
        root.gpuIdleMsPath = discovered.gpuIdleMsPath
        root.gpuFreqActPath = discovered.gpuFreqActPath
        root.gpuFreqMaxPath = discovered.gpuFreqMaxPath
        root.gpuTempPath = discovered.gpuTempPath
        root.gpuVramUsedPath = discovered.gpuVramUsedPath
        root.gpuVramTotalPath = discovered.gpuVramTotalPath
        root.zramMmStatPath = discovered.zramMmStatPath
        root.zramDisksizePath = discovered.zramDisksizePath
        root.cpufreqMaxPath = discovered.cpufreqMaxPath
        root.cpufreqGovPath = discovered.cpufreqGovPath
        root.cpufreqEppPath = discovered.cpufreqEppPath
        root.batStatusPath = discovered.batStatusPath
        root.batCapacityPath = discovered.batCapacityPath
        root.batPowerPath = discovered.batPowerPath
        root.batVoltagePath = discovered.batVoltagePath
        root.batCurrentPath = discovered.batCurrentPath
        root.acOnlinePath = discovered.acOnlinePath
        root.diskDevices = discovered.devices
        root.diskSnapshot = null

        if (JSON.stringify(discovered.cpufreqCurPaths) !== JSON.stringify(root.cpufreqCurPaths)) {
          root.cpufreqCurPaths = discovered.cpufreqCurPaths
          var cfVals = []
          for (var c = 0; c < discovered.cpufreqCurPaths.length; c++) cfVals.push(-1)
          root._cpufreqBuf = cfVals.slice()
          root.cpufreqValuesKhz = cfVals
        }

        var specs = []
        for (var i = 0; i < discovered.platformSensors.length; i++) {
          specs.push({
            index: i,
            path: discovered.platformSensors[i].path,
            kind: discovered.platformSensors[i].kind,
            label: discovered.platformSensors[i].label
          })
        }
        if (JSON.stringify(specs) !== JSON.stringify(root.platformSensorSpecs)) {
          root.platformSensorSpecs = specs
          var values = []
          for (var j = 0; j < specs.length; j++) values.push(-1)
          root._sensorValBuf = values.slice()
          root.platformSensorValues = values
        }

        var nextFans = []
        for (var f = 0; f < discovered.fans.length; f++) {
          nextFans.push({
            pos: f,
            index: discovered.fans[f].index,
            path: discovered.fans[f].path,
            label: discovered.fans[f].label
          })
        }
        if (JSON.stringify(nextFans) !== JSON.stringify(root.fanSpecs)) {
          root.fanSpecs = nextFans
          var fVals = []
          for (var g = 0; g < nextFans.length; g++) fVals.push(-1)
          root.fanValues = fVals
        }

        if (root.gpuFreqMaxPath !== "") gpuFreqMaxFile.reload()
        if (root.gpuVramTotalPath !== "") gpuVramTotalFile.reload()
        if (root.zramDisksizePath !== "") zramDisksizeFile.reload()
        if (root.cpufreqMaxPath !== "") cpufreqMaxFile.reload()
        if (root.cpufreqGovPath !== "") cpufreqGovFile.reload()
        if (root.cpufreqEppPath !== "") cpufreqEppFile.reload()
        root.sample()
      }
    }
  }

  Process {
    id: filesystemProc
    command: ["df", "-P", "-k", "-l", "-T"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var all = Model.parseFilesystems(text)
        var extras = []
        for (var i = 0; i < all.length; i++) {
          if (all[i].mount === "/") {
            root.filesystemPercent = all[i].percent
            root.filesystemUsed = all[i].used
            root.filesystemTotal = all[i].total
          } else {
            extras.push(all[i])
          }
        }
        root.extraFilesystems = extras
      }
    }
  }

  Process {
    id: topProcsProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.topProcesses = Model.parseTopProcesses(text)
    }
  }

  Process {
    id: powerListProc
    command: ["omarchy-powerprofiles-list", "--active-state"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = Model.parsePowerProfiles(text)
        root.powerProfiles = parsed.profiles
        root.activePowerProfile = parsed.active
      }
    }
  }

  Process {
    id: powerSetProc
    onExited: {
      if (!powerListProc.running) powerListProc.running = true
      if (root.cpufreqGovPath !== "") cpufreqGovFile.reload()
      if (root.cpufreqEppPath !== "") cpufreqEppFile.reload()
    }
  }

  Process {
    id: killProc
    onExited: function(exitCode) {
      if (exitCode !== 0) root.procActionError = "Failed to signal process"
      root.refreshTopProcesses()
    }
  }

  Component.onCompleted: {
    discoveryProc.running = true
  }
}
