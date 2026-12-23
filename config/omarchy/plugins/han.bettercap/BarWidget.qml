import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BettercapLogic.js" as Logic

BarWidget {
  id: root
  moduleName: "han.bettercap"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Configurable via plugin settings / `omarchy bar set`
  property string apiUrl: "http://127.0.0.1:8081"
  property string uiUrl: "http://127.0.0.1"
  property string apiUser: "user"
  property string apiPass: "pass"
  property string interfaceName: "wlp0s20f3"
  property int refreshSeconds: 3
  property bool ecoMode: true

  // Runtime state (avoid colliding with Item properties like state/enabled/visible)
  property bool popupOpen: false
  property string activeTab: "devices" // "devices" | "logs" | "modules"
  property string connStatus: "offline" // "offline" | "connecting" | "connected" | "auth_error"
  property var hosts: []
  property var events: []
  property var modules: ({})
  property var envMap: ({})
  property var pendingModuleStates: ({})
  property var ouiCache: ({})
  property var hostStaleMap: ({})
  property var deviceHints: ({})
  property bool probeBusy: false
  property bool ouiBusy: false
  readonly property string ouiDbPath: decodeURIComponent(String(Qt.resolvedUrl("oui.tsv")).replace(/^file:\/\//, ""))
  readonly property string probeScriptPath: decodeURIComponent(String(Qt.resolvedUrl("probe_device.py")).replace(/^file:\/\//, ""))
  property string ifaceName: ""
  property string ifaceIp: ""
  property string gatewayIp: ""
  property string gatewayVendor: ""
  property string statusMessage: ""
  property bool statusIsError: false
  property string searchQuery: ""
  property string logSearchQuery: ""
  property string logCategory: "all" // "all" | "sniff" | "endpoint" | "dns" | "http" | "sys"
  property bool logsPaused: false
  property bool requestBusy: false
  property bool eventsBusy: false
  property int maxResponseBytes: 1048576

  // Background daemon launch state (no-sudo capability check)
  property string bgCapStatus: "unknown" // "unknown" | "ready" | "needs_bind" | "missing"
  property bool bgStarting: false
  property int bgStartAttempts: 0
  property bool ecoPausedProbe: false
  property bool ecoAppliedOnce: false
  readonly property string setupCapCmd: "sudo setcap cap_net_raw,cap_net_admin,cap_net_bind_service+eip /usr/bin/bettercap"

  // Selected target device, expanded module card, and ARP restart debounce
  property string expandedDeviceKey: ""
  property string expandedModuleKey: ""
  property string sniffTargetIp: ""
  property string arpTargetIp: ""
  property real lastArpStopMs: 0
  property string pendingArpCmd: ""

  // Editable draft values for module config cards (synced from envMap when not editing)
  property string cfgSniffFilter: ""
  property bool cfgSniffVerbose: false
  property string cfgHttpProxyPort: "8080"
  property bool cfgHttpSslstrip: false
  property string cfgHttpProxyScript: ""
  property string cfgDnsProxyPort: "53"
  property string cfgDnsProxyAddr: ""
  property string cfgDnsProxyScript: ""
  property string cfgDnsSpoofDomains: ""
  property string cfgDnsSpoofAddr: ""
  property bool cfgDnsSpoofAll: false
  property string cfgArpTargets: ""
  property bool cfgArpFullDuplex: false
  property bool cfgArpInternal: false
  property bool cfgDraftInitialized: false

  // Scroll preservation state across background refreshes
  property string lastHostsSig: ""
  property string lastEventsSig: ""
  property int unseenLogCount: 0
  property int hoveredDeviceIndex: -1
  property real deviceRememberedY: 0
  property real logRememberedY: 0
  property string logAnchorKey: ""
  property real logAnchorOffset: 0
  property int logAnchorFallbackIdx: 0
  property bool logRestoring: false
  property bool deviceRestoring: false

  readonly property var filteredHosts: Logic.filterHosts(root.hosts, root.searchQuery)
  readonly property var filteredEvents: Logic.filterEvents(root.events, root.logCategory, root.logSearchQuery)
  readonly property int deviceCount: root.hosts.length
  readonly property bool isConnected: root.connStatus === "connected"
  readonly property string barIcon: "\u{F0002}" // md-lan
  readonly property real deviceRowEstimate: Style.font.caption * 2 + Style.space(26)
  readonly property real deviceListHeight: Math.min(
    Math.max(
      root.deviceRowEstimate,
      root.filteredHosts.length * root.deviceRowEstimate + (root.expandedDeviceKey !== "" ? Style.space(164) : 0)
    ),
    Style.space(360)
  )

  function close() {
    root.popupOpen = false
  }

  function safeApiUrl() {
    return Logic.normalizeUrl(root.apiUrl, "http://127.0.0.1:8081")
  }

  function safeUiUrl() {
    return Logic.normalizeUrl(root.uiUrl, "http://127.0.0.1")
  }

  function authHeader() {
    return "Basic " + Logic.encodeBase64(root.apiUser + ":" + root.apiPass)
  }

  function setStatus(msg, isError) {
    root.statusMessage = Logic.cleanText(msg, 120)
    root.statusIsError = Boolean(isError)
    statusClearTimer.restart()
  }

  function stopAllScrollAnimations() {
    deviceWheel.stop()
    logWheel.stop()
    modulesWheel.stop()
  }

  function resetDeviceScroll() {
    deviceWheel.stop()
    root.deviceRememberedY = 0
    root.hoveredDeviceIndex = -1
    devicePointerGate.reset()
    deviceList.contentY = 0
  }

  function restoreDeviceScroll() {
    if (!root.deviceRestoring) return
    var maxY = Math.max(0, deviceList.contentHeight - deviceList.height)
    var target = Math.max(0, Math.min(root.deviceRememberedY, maxY))
    deviceList.contentY = target
    root.deviceRememberedY = target
    root.deviceRestoring = false
  }

  function captureLogAnchor() {
    var y = Math.max(0, logList.contentY)
    root.logRememberedY = y
    var idx = logList.indexAt(Style.space(12), y + Style.space(2))
    var list = root.filteredEvents
    if (idx >= 0 && idx < list.length) {
      var item = logList.itemAtIndex(idx)
      root.logAnchorKey = list[idx].key || ""
      root.logAnchorOffset = item ? Math.max(0, y - item.y) : 0
      root.logAnchorFallbackIdx = idx
    } else {
      root.logAnchorKey = ""
      root.logAnchorOffset = 0
      root.logAnchorFallbackIdx = 0
    }
  }

  function restoreLogScroll() {
    if (!root.logRestoring) return
    if (logList.height <= 0) {
      root.logRestoring = false
      return
    }
    var list = root.filteredEvents
    if (list.length === 0 || root.logRememberedY <= Style.space(12)) {
      logList.contentY = 0
      root.logRememberedY = 0
      root.unseenLogCount = 0
      root.logRestoring = false
      return
    }
    var targetIdx = -1
    if (root.logAnchorKey !== "") {
      var start = Math.max(0, root.logAnchorFallbackIdx)
      for (var i = start; i < list.length; i++) {
        if (list[i].key === root.logAnchorKey) {
          targetIdx = i
          break
        }
      }
      if (targetIdx === -1) {
        for (var j = 0; j < start && j < list.length; j++) {
          if (list[j].key === root.logAnchorKey) {
            targetIdx = j
            break
          }
        }
      }
    }
    if (targetIdx >= 0) {
      logList.positionViewAtIndex(targetIdx, ListView.Beginning)
      var maxY = Math.max(0, logList.contentHeight - logList.height)
      var adjusted = Math.max(0, Math.min(maxY, logList.contentY + root.logAnchorOffset))
      logList.contentY = adjusted
      root.logRememberedY = adjusted
    } else {
      var clampMax = Math.max(0, logList.contentHeight - logList.height)
      var clamped = Math.max(0, Math.min(clampMax, root.logRememberedY))
      logList.contentY = clamped
      root.logRememberedY = clamped
    }
    root.logRestoring = false
  }

  function resetLogScroll() {
    logWheel.stop()
    root.logAnchorKey = ""
    root.logAnchorOffset = 0
    root.logAnchorFallbackIdx = 0
    root.logRememberedY = 0
    root.unseenLogCount = 0
    logList.contentY = 0
  }

  function clearConnectionState() {
    root.hosts = []
    root.events = []
    root.modules = ({})
    root.envMap = ({})
    root.pendingModuleStates = ({})
    root.hostStaleMap = ({})
    root.lastHostsSig = ""
    root.lastEventsSig = ""
    root.unseenLogCount = 0
    root.expandedDeviceKey = ""
    root.sniffTargetIp = ""
    root.arpTargetIp = ""
    root.pendingArpCmd = ""
    root.cfgDraftInitialized = false
    root.ecoPausedProbe = false
    root.ecoAppliedOnce = false
    ecoPauseTimer.stop()
    arpRestartTimer.stop()
  }

  function envBool(key) {
    var v = String(root.envMap[key] || "").toLowerCase()
    return v === "true" || v === "1" || v === "yes"
  }

  function envStr(key, fallback) {
    var v = root.envMap[key]
    return (v !== undefined && v !== null) ? String(v) : (fallback || "")
  }

  function syncDraftsFromEnv(force) {
    if (!root.envMap) return
    if (force || !root.cfgDraftInitialized) {
      root.cfgSniffFilter = root.envStr("net.sniff.filter", "")
      root.cfgSniffVerbose = root.envBool("net.sniff.verbose")
      root.cfgHttpProxyPort = root.envStr("http.proxy.port", "8080")
      root.cfgHttpSslstrip = root.envBool("http.proxy.sslstrip")
      root.cfgHttpProxyScript = root.envStr("http.proxy.script", "")
      root.cfgDnsProxyPort = root.envStr("dns.proxy.port", "53")
      root.cfgDnsProxyAddr = root.envStr("dns.proxy.address", "")
      root.cfgDnsProxyScript = root.envStr("dns.proxy.script", "")
      root.cfgDnsSpoofDomains = root.envStr("dns.spoof.domains", "")
      root.cfgDnsSpoofAddr = root.envStr("dns.spoof.address", "")
      root.cfgDnsSpoofAll = root.envBool("dns.spoof.all")
      root.cfgArpTargets = root.envStr("arp.spoof.targets", "")
      root.cfgArpFullDuplex = root.envBool("arp.spoof.fullduplex")
      root.cfgArpInternal = root.envBool("arp.spoof.internal")
      root.cfgDraftInitialized = true
    }
  }

  function setPendingModule(modName, running, graceMs) {
    var nextPending = ({})
    var now = Date.now()
    for (var k in root.pendingModuleStates) {
      if (k !== modName && root.pendingModuleStates[k].until > now) {
        nextPending[k] = root.pendingModuleStates[k]
      }
    }
    nextPending[modName] = { running: Boolean(running), until: now + (graceMs || 1800) }
    root.pendingModuleStates = nextPending

    var nextMods = ({})
    for (var mk in root.modules) nextMods[mk] = root.modules[mk]
    nextMods[modName] = Boolean(running)
    root.modules = nextMods
  }

  function applyPendingModules(serverModules) {
    var now = Date.now()
    var merged = ({})
    for (var k in serverModules) merged[k] = Boolean(serverModules[k])
    var nextPending = ({})
    for (var pk in root.pendingModuleStates) {
      var entry = root.pendingModuleStates[pk]
      if (!entry || entry.until <= now) continue
      if (Boolean(serverModules[pk]) === Boolean(entry.running)) {
        // Server caught up to requested state.
        continue
      }
      merged[pk] = Boolean(entry.running)
      nextPending[pk] = entry
    }
    root.pendingModuleStates = nextPending
    return merged
  }

  // Bettercap's arp.spoof falls back to the entire subnet when no target is set.
  function rejectMissingArpTarget(vars) {
    if (String((vars && vars["arp.spoof.targets"]) || "").trim() !== "") return false
    root.setStatus(strings.t("msg.arpNeedsTarget"), true)
    return true
  }

  function startModuleWithVars(modName, vars, ensureRecon) {
    if (modName === "arp.spoof" && rejectMissingArpTarget(vars)) return
    var cmds = []
    if (ensureRecon && !Boolean(root.modules["net.recon"])) {
      cmds.push("net.recon on")
    }
    if (vars && typeof vars === "object") {
      var keys = Object.keys(vars)
      for (var i = 0; i < keys.length; i++) {
        var setCmd = Logic.formatSetCmd(keys[i], vars[keys[i]])
        if (setCmd !== "") cmds.push(setCmd)
      }
    }
    var alreadyRunning = Boolean(root.modules[modName])
    if (!alreadyRunning) {
      cmds.push(modName + " on")
    }
    if (cmds.length === 0) return
    var fullCmd = cmds.join("; ")

    // Bettercap's arp.spoof tears down ARP tables asynchronously on `off`.
    // Wait briefly before restarting to avoid silent failure on rapid off -> on.
    if (modName === "arp.spoof" && !alreadyRunning) {
      var sinceStop = Date.now() - root.lastArpStopMs
      if (root.lastArpStopMs > 0 && sinceStop < 1200) {
        root.setPendingModule("arp.spoof", true, 2800)
        root.pendingArpCmd = fullCmd
        arpRestartTimer.interval = Math.max(250, 1200 - sinceStop)
        arpRestartTimer.restart()
        root.setStatus(strings.t("msg.restartingArp"), false)
        return
      }
    }

    root.setPendingModule(modName, true, 2000)
    if (ensureRecon) root.setPendingModule("net.recon", true, 2000)
    root.runCommand(fullCmd)
  }

  function applyModuleVars(vars) {
    if (vars && vars["arp.spoof.targets"] !== undefined && rejectMissingArpTarget(vars)) return
    var cmds = []
    if (vars && typeof vars === "object") {
      var keys = Object.keys(vars)
      for (var i = 0; i < keys.length; i++) {
        var setCmd = Logic.formatSetCmd(keys[i], vars[keys[i]])
        if (setCmd !== "") cmds.push(setCmd)
      }
    }
    if (cmds.length > 0) {
      root.runCommand(cmds.join("; "))
    }
  }

  function applyOuiFallback(hostList) {
    var missing = []
    var seen = ({})
    var out = []
    for (var i = 0; i < hostList.length; i++) {
      var h = hostList[i]
      if (!h.randomizedMac && h.vendor === "") {
        var prefix = Logic.macOuiPrefix(h.mac)
        if (prefix !== "") {
          if (Object.prototype.hasOwnProperty.call(root.ouiCache, prefix)) {
            var cached = root.ouiCache[prefix]
            if (cached !== "") {
              h.vendor = cached
              h.vendorShort = Logic.shortVendorName(cached)
            }
          } else if (!seen[prefix]) {
            seen[prefix] = true
            missing.push(prefix)
          }
        }
      }
      out.push(h)
    }
    if (missing.length > 0 && !root.ouiBusy) {
      root.lookupOuiPrefixes(missing)
    }
    return out
  }

  function lookupOuiPrefixes(prefixes) {
    if (root.ouiBusy || !prefixes || prefixes.length === 0) return
    var safe = []
    for (var i = 0; i < prefixes.length && i < 24; i++) {
      var p = String(prefixes[i] || "").toUpperCase()
      if (/^[0-9A-F]{6}$/.test(p)) safe.push(p)
    }
    if (safe.length === 0) return

    root.ouiBusy = true
    var nextCache = ({})
    for (var k in root.ouiCache) nextCache[k] = root.ouiCache[k]
    for (var j = 0; j < safe.length; j++) nextCache[safe[j]] = ""
    root.ouiCache = nextCache

    ouiLookupProcess.command = [
      "sh", "-c",
      'db="$1"; shift; [ -f "$db" ] || exit 0; printf "%s\\n" "$@" | awk -F"\\t" "NR==FNR{w[\\$1]=1;next} (\\$1 in w){print \\$1 \\"\\t\\" \\$2}" - "$db"',
      "sh",
      root.ouiDbPath
    ].concat(safe)
    ouiLookupProcess.running = false
    ouiLookupProcess.running = true
  }

  function mergeDeviceHints(newHints) {
    if (!newHints || typeof newHints !== "object") return
    var next = ({})
    for (var k in root.deviceHints) next[k] = root.deviceHints[k]
    var count = 0
    for (var ip in newHints) {
      var incoming = newHints[ip]
      if (!incoming || typeof incoming !== "object") continue
      var prev = next[ip] || { name: "", model: "", vendor: "", os: "", services: [], sources: [] }
      var model = incoming.model ? Logic.cleanText(incoming.model, 48) : (prev.model || "")
      var decoded = model !== "" ? Logic.lookupAppleModel(model) : ""
      if (decoded !== "") model = decoded
      var services = (prev.services || []).slice()
      var inSvcs = Array.isArray(incoming.services) ? incoming.services : []
      for (var i = 0; i < inSvcs.length; i++) {
        if (services.indexOf(inSvcs[i]) === -1 && services.length < 6) services.push(inSvcs[i])
      }
      var sources = (prev.sources || []).slice()
      var inSrcs = Array.isArray(incoming.sources) ? incoming.sources : []
      for (var j = 0; j < inSrcs.length; j++) {
        if (sources.indexOf(inSrcs[j]) === -1 && sources.length < 6) sources.push(inSrcs[j])
      }
      next[ip] = {
        name: (incoming.name && !prev.name) ? Logic.cleanText(incoming.name, 48) : (prev.name || Logic.cleanText(incoming.name, 48)),
        model: model,
        vendor: incoming.vendor ? Logic.cleanText(incoming.vendor, 32) : (prev.vendor || ""),
        os: incoming.os ? Logic.cleanText(incoming.os, 28) : (prev.os || ""),
        services: services,
        sources: sources
      }
      count++
    }
    root.deviceHints = next
    return count
  }

  function runDeepProbe(singleIp) {
    if (root.probeBusy) return
    var ips = []
    if (singleIp && Logic.isSafeIp(singleIp) && singleIp.indexOf(":") === -1) {
      ips.push(singleIp)
    } else {
      if (root.gatewayIp && Logic.isSafeIp(root.gatewayIp) && root.gatewayIp.indexOf(":") === -1) {
        ips.push(root.gatewayIp)
      }
      for (var i = 0; i < root.hosts.length && ips.length < 48; i++) {
        var ip = String(root.hosts[i].ip || "")
        if (Logic.isSafeIp(ip) && ip.indexOf(":") === -1 && ips.indexOf(ip) === -1) {
          ips.push(ip)
        }
      }
    }
    root.probeBusy = true
    root.setStatus(strings.t("msg.probing"), false)
    // Also grab passive clues from recent events once during Deep Probe.
    if (root.isConnected && !root.eventsBusy) {
      root.fetchEvents()
    }
    deepProbeProcess.command = ["python3", root.probeScriptPath].concat(ips)
    deepProbeProcess.running = false
    deepProbeProcess.running = true
  }

  function deviceKey(host) {
    if (!host) return ""
    return String(host.ip || host.mac || "")
  }

  function toggleDeviceExpanded(host, index) {
    var key = root.deviceKey(host)
    if (key === "") return
    if (root.expandedDeviceKey === key) {
      root.expandedDeviceKey = ""
    } else {
      root.expandedDeviceKey = key
      Qt.callLater(function() {
        if (deviceList.visible && index >= 0 && index < root.filteredHosts.length) {
          deviceList.positionViewAtIndex(index, ListView.Contain)
          root.deviceRememberedY = Math.max(0, deviceList.contentY)
        }
      })
    }
  }

  function toggleModuleExpanded(modKey) {
    if (root.expandedModuleKey === modKey) {
      root.expandedModuleKey = ""
    } else {
      root.syncDraftsFromEnv(true)
      root.expandedModuleKey = modKey
      Qt.callLater(function() {
        if (!modulesFlick.visible) return
        modulesFlick.contentY = Math.min(
          Math.max(0, modulesFlick.contentHeight - modulesFlick.height),
          modulesFlick.contentY
        )
      })
    }
  }

  function filterLogsForDevice(ip, mac) {
    var target = Logic.isSafeIp(ip) ? String(ip).trim() : Logic.cleanText(mac, 32)
    if (target === "") return
    root.logCategory = "all"
    root.logSearchQuery = target
    root.activeTab = "logs"
    root.setStatus(strings.t("msg.filteredLogs").arg(target), false)
  }

  function toggleSniffTarget(ip) {
    var target = String(ip || "").trim()
    if (!Logic.isSafeIp(target)) {
      root.setStatus(strings.t("msg.invalidTarget"), true)
      return
    }
    if (Boolean(root.modules["net.sniff"]) && root.sniffTargetIp === target) {
      root.sniffTargetIp = ""
      root.stopModule("net.sniff")
    } else {
      root.sniffTargetIp = target
      root.cfgSniffFilter = "host " + target
      root.startModuleWithVars("net.sniff", { "net.sniff.filter": "host " + target }, false)
    }
  }

  function clearSniffFilter() {
    root.sniffTargetIp = ""
    root.cfgSniffFilter = ""
    if (Boolean(root.modules["net.sniff"])) {
      root.runCommand('set net.sniff.filter ""')
    } else {
      root.setPendingModule("net.sniff", true, 1800)
      root.runCommand('set net.sniff.filter ""; net.sniff on')
    }
  }

  function toggleArpTarget(ip) {
    var target = String(ip || "").trim()
    if (!Logic.isSafeIp(target)) {
      root.setStatus(strings.t("msg.invalidTarget"), true)
      return
    }
    if (Boolean(root.modules["arp.spoof"]) && root.arpTargetIp === target) {
      root.stopModule("arp.spoof")
    } else {
      root.arpTargetIp = target
      root.cfgArpTargets = target
      root.startModuleWithVars("arp.spoof", {
        "arp.spoof.targets": target,
        "arp.spoof.fullduplex": root.cfgArpFullDuplex ? "true" : "false",
        "arp.spoof.internal": root.cfgArpInternal ? "true" : "false"
      }, true)
    }
  }

  function runTargetCommand(cmdText, ip, mac) {
    var expanded = Logic.expandTargetTemplate(cmdText, ip, mac)
    root.runCommand(expanded)
  }

  function setDeviceAlias(mac, name) {
    var cmd = Logic.formatAliasCmd(mac, name)
    if (cmd === "") {
      root.setStatus(strings.t("msg.invalidTarget"), true)
      return
    }
    root.runCommand(cmd)
  }

  function rescanDevices() {
    root.lastHostsSig = ""
    root.expandedDeviceKey = ""
    if (Boolean(root.modules["net.recon"])) {
      root.runCommand("net.clear")
    } else {
      root.setPendingModule("net.recon", true, 1800)
      root.runCommand("net.clear; net.recon on")
    }
  }

  function applyEcoBaseline() {
    if (!root.ecoMode || !root.isConnected || root.ecoAppliedOnce) return
    root.ecoAppliedOnce = true
    var cmds = [
      "events.ignore zeroconf.browsing",
      "set net.probe.throttle 100"
    ]
    if (Boolean(root.modules["zerogod"])) {
      cmds.push("zerogod.discovery off")
    }
    root.runCommand(cmds.join("; "), true)
  }

  function pauseIdleProbing() {
    if (!root.ecoMode || root.popupOpen || !root.isConnected) return
    // Keep probing untouched while active capture/MITM modules are running.
    if (Boolean(root.modules["net.sniff"]) || Boolean(root.modules["arp.spoof"])) return
    var cmds = []
    if (Boolean(root.modules["net.probe"])) {
      cmds.push("net.probe off")
      root.setPendingModule("net.probe", false, 1800)
      root.ecoPausedProbe = true
    }
    if (Boolean(root.modules["zerogod"])) {
      cmds.push("zerogod.discovery off")
      root.setPendingModule("zerogod", false, 1800)
    }
    if (cmds.length > 0) {
      root.runCommand(cmds.join("; "), true)
    }
  }

  function resumeIdleProbing() {
    if (!root.ecoMode || !root.isConnected) return
    if (root.ecoPausedProbe) {
      root.ecoPausedProbe = false
      if (!Boolean(root.modules["net.probe"])) {
        root.setPendingModule("net.probe", true, 1800)
        root.runCommand("set net.probe.throttle 100; net.probe on", true)
      }
    }
  }

  function toggleEcoMode() {
    root.ecoMode = !root.ecoMode
    if (root.ecoMode) {
      root.ecoAppliedOnce = false
      root.applyEcoBaseline()
      root.setStatus(strings.t("msg.ecoOn"), false)
    } else {
      ecoPauseTimer.stop()
      root.ecoPausedProbe = false
      if (root.isConnected) {
        root.runCommand("set net.probe.throttle 10", true)
      }
      root.setStatus(strings.t("msg.ecoOff"), false)
    }
  }

  function refreshAll() {
    root.fetchSession()
    // Only fetch large /api/events payloads while the Logs tab is actually open.
    if (root.isConnected && root.activeTab === "logs" && !root.logsPaused) {
      root.fetchEvents()
    }
  }

  function fetchSession() {
    if (root.requestBusy) return
    root.requestBusy = true
    if (root.connStatus === "offline") {
      root.connStatus = "connecting"
    }

    var xhr = new XMLHttpRequest()
    xhr.open("GET", root.safeApiUrl() + "/api/session")
    xhr.setRequestHeader("Authorization", root.authHeader())
    xhr.timeout = 2500

    xhr.onreadystatechange = function() {
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      root.requestBusy = false

      if (xhr.status === 401 || xhr.status === 403) {
        root.connStatus = "auth_error"
        root.clearConnectionState()
        return
      }

      if (xhr.status < 200 || xhr.status >= 300) {
        root.connStatus = "offline"
        root.hosts = []
        root.modules = ({})
        root.lastHostsSig = ""
        return
      }

      var raw = xhr.responseText || ""
      if (raw.length > root.maxResponseBytes) {
        root.setStatus(strings.t("msg.commandErr").arg("response too large"), true)
        return
      }

      try {
        var payload = JSON.parse(raw)
        var parsed = Logic.parseSession(payload)
        var enrichedHosts = root.applyOuiFallback(parsed.hosts)
        var nextStaleMap = ({})
        for (var si = 0; si < enrichedHosts.length; si++) {
          var sh = enrichedHosts[si]
          if (sh.staleLabel) {
            nextStaleMap[root.deviceKey(sh)] = sh.staleLabel
          }
        }
        root.hostStaleMap = nextStaleMap

        var hostSig = Logic.hostsSignature(enrichedHosts)
        if (hostSig !== root.lastHostsSig) {
          deviceWheel.stop()
          root.deviceRememberedY = deviceList.visible ? Math.max(0, deviceList.contentY) : root.deviceRememberedY
          root.deviceRestoring = true
          root.hoveredDeviceIndex = -1
          root.lastHostsSig = hostSig
          root.hosts = enrichedHosts
          Qt.callLater(root.restoreDeviceScroll)
        }
        var mergedModules = root.applyPendingModules(parsed.modules)
        root.modules = mergedModules
        root.envMap = parsed.env || ({})
        root.syncDraftsFromEnv(false)

        // Sync active target indicators from real Bettercap env (respecting pending optimistic states)
        if (!root.pendingModuleStates["net.sniff"]) {
          if (!mergedModules["net.sniff"]) {
            root.sniffTargetIp = ""
          } else {
            var envSniffIp = Logic.parseSniffHostIp(root.envMap["net.sniff.filter"])
            if (envSniffIp !== "") root.sniffTargetIp = envSniffIp
          }
        }
        if (!root.pendingModuleStates["arp.spoof"]) {
          if (!mergedModules["arp.spoof"]) {
            root.arpTargetIp = ""
          } else {
            var envArp = String(root.envMap["arp.spoof.targets"] || "").trim()
            if (Logic.isSafeIp(envArp)) root.arpTargetIp = envArp
          }
        }

        root.ifaceName = parsed.ifaceName
        root.ifaceIp = parsed.ifaceIp
        root.gatewayIp = parsed.gatewayIp
        root.gatewayVendor = parsed.gatewayVendor
        root.connStatus = "connected"
        root.applyEcoBaseline()
        if (root.bgStarting) {
          root.bgStarting = false
          startupPollTimer.stop()
          root.setStatus(strings.t("msg.bgReady"), false)
        }
      } catch (e) {
        root.connStatus = "offline"
        root.hosts = []
        root.modules = ({})
        root.lastHostsSig = ""
      }
    }

    xhr.ontimeout = function() {
      root.requestBusy = false
      root.connStatus = "offline"
    }

    xhr.onerror = function() {
      root.requestBusy = false
      root.connStatus = "offline"
    }

    xhr.send()
  }

  function fetchEvents() {
    if (root.eventsBusy || root.logsPaused) return
    root.eventsBusy = true

    var xhr = new XMLHttpRequest()
    xhr.open("GET", root.safeApiUrl() + "/api/events?n=80")
    xhr.setRequestHeader("Authorization", root.authHeader())
    xhr.timeout = 2500

    xhr.onreadystatechange = function() {
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      root.eventsBusy = false
      if (xhr.status < 200 || xhr.status >= 300) return

      var raw = xhr.responseText || ""
      if (raw.length > root.maxResponseBytes) return

      try {
        var payload = JSON.parse(raw)
        var parsedEvents = Logic.parseEvents(payload)
        var evSig = Logic.eventsSignature(parsedEvents)
        if (evSig === root.lastEventsSig) return

        var currentLogY = logList.visible ? logList.contentY : root.logRememberedY
        var wasScrolledDown = currentLogY > Style.space(12)
        if (wasScrolledDown) {
          logWheel.stop()
          if (logList.visible) root.captureLogAnchor()
          var added = Logic.countPrependedEvents(root.events, parsedEvents)
          if (added > 0) {
            root.unseenLogCount = Math.min(999, root.unseenLogCount + added)
          }
        } else {
          root.logAnchorKey = ""
          root.logAnchorOffset = 0
          root.logRememberedY = 0
          root.unseenLogCount = 0
        }

        root.logRestoring = true
        root.lastEventsSig = evSig
        root.events = parsedEvents
        var evHints = Logic.extractEventHints(parsedEvents)
        if (Object.keys(evHints).length > 0) {
          root.mergeDeviceHints(evHints)
        }
        Qt.callLater(root.restoreLogScroll)
      } catch (e) {}
    }

    xhr.ontimeout = function() { root.eventsBusy = false }
    xhr.onerror = function() { root.eventsBusy = false }
    xhr.send()
  }

  function runCommand(cmdText, silent) {
    var cmd = Logic.cleanText(cmdText, 240)
    if (cmd === "") {
      if (!silent) root.setStatus(strings.t("msg.emptyCmd"), true)
      return
    }

    var xhr = new XMLHttpRequest()
    xhr.open("POST", root.safeApiUrl() + "/api/session")
    xhr.setRequestHeader("Authorization", root.authHeader())
    xhr.setRequestHeader("Content-Type", "application/json")
    xhr.timeout = 4000

    xhr.onreadystatechange = function() {
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      if (xhr.status === 401 || xhr.status === 403) {
        root.connStatus = "auth_error"
        if (!silent) root.setStatus(strings.t("status.authError"), true)
        return
      }
      if (xhr.status >= 200 && xhr.status < 300) {
        var msg = cmd
        try {
          var body = JSON.parse(xhr.responseText || "{}")
          if (body.error) {
            if (!silent) root.setStatus(strings.t("msg.commandErr").arg(Logic.cleanText(body.error, 80)), true)
            refreshSoonTimer.restart()
            return
          }
          if (body.success === false) {
            if (!silent) root.setStatus(strings.t("msg.commandErr").arg(Logic.cleanText(body.msg || cmd, 80)), true)
            refreshSoonTimer.restart()
            return
          }
          if (body.msg) {
            msg = Logic.cleanText(body.msg, 80)
          }
        } catch (e) {}
        if (!silent) root.setStatus(strings.t("msg.commandOk").arg(msg), false)
        refreshSoonTimer.restart()
      } else {
        var errText = xhr.status === 0 ? strings.t("status.offline") : ("HTTP " + xhr.status)
        var errRaw = String(xhr.responseText || "").trim()
        if (errRaw !== "") {
          try {
            var errBody = JSON.parse(errRaw)
            if (errBody.error) errText = Logic.cleanText(errBody.error, 96)
            else if (errBody.msg) errText = Logic.cleanText(errBody.msg, 96)
          } catch (e) {
            // Bettercap returns plain text error messages on HTTP 400.
            errText = Logic.cleanText(errRaw, 96)
          }
        }
        if (!silent) root.setStatus(strings.t("msg.commandErr").arg(errText), true)
        refreshSoonTimer.restart()
      }
    }

    xhr.ontimeout = function() {
      if (!silent) root.setStatus(strings.t("msg.timeout"), true)
    }

    xhr.send(JSON.stringify({ cmd: cmd }))
  }

  function toggleModule(modName) {
    var running = Boolean(root.modules[modName])
    if (running) {
      root.stopModule(modName)
    } else {
      root.setPendingModule(modName, true, 1800)
      root.runCommand(modName + " on")
    }
  }

  function stopModule(modName) {
    if (modName === "arp.spoof") {
      root.lastArpStopMs = Date.now()
      root.pendingArpCmd = ""
      arpRestartTimer.stop()
      root.arpTargetIp = ""
    } else if (modName === "net.sniff") {
      root.sniffTargetIp = ""
    }
    root.setPendingModule(modName, false, 1800)
    root.runCommand(modName + " off")
  }

  function checkCapabilities() {
    capCheckProcess.running = false
    capCheckProcess.running = true
  }

  function startBettercapBackground() {
    var iface = Logic.isSafeInterfaceName(root.interfaceName) ? root.interfaceName : "wlp0s20f3"
    var evalExpr = root.ecoMode
      ? "events.ignore zeroconf.browsing; set net.probe.throttle 100"
      : "events.ignore zeroconf.browsing"
    startProcess.command = [
      "sh", "-c",
      'mkdir -p "$HOME/.cache" && setsid -f bettercap -iface "$1" -no-history -caplet http-ui -eval "$2" -no-colors -silent </dev/null >"$HOME/.cache/han-bettercap.log" 2>&1',
      "sh",
      iface,
      evalExpr
    ]
    startProcess.running = false
    startProcess.running = true
    root.ecoAppliedOnce = false
    root.bgStarting = true
    root.bgStartAttempts = 0
    startupPollTimer.restart()
    root.setStatus(strings.t("msg.startedBg"), false)
  }

  function stopBettercapDaemon() {
    var cleanupCmds = []
    var needGrace = false
    if (Boolean(root.modules["arp.spoof"])) {
      cleanupCmds.push("arp.spoof off")
      needGrace = true
    }
    if (Boolean(root.modules["net.sniff"])) cleanupCmds.push("net.sniff off")
    if (Boolean(root.modules["net.probe"])) cleanupCmds.push("net.probe off")
    if (Boolean(root.modules["zerogod"])) cleanupCmds.push("zerogod.discovery off")

    root.setStatus(strings.t("msg.stopping"), false)
    root.bgStarting = false
    startupPollTimer.stop()
    ecoPauseTimer.stop()
    arpRestartTimer.stop()
    root.pendingArpCmd = ""

    if (cleanupCmds.length > 0) {
      root.runCommand(cleanupCmds.join("; "), true)
      stopDaemonTimer.interval = needGrace ? 700 : 250
      stopDaemonTimer.restart()
    } else {
      root.terminateBettercapProcess()
    }
  }

  function terminateBettercapProcess() {
    stopProcess.command = ["sh", "-c", 'pkill -TERM -u "$(id -un)" -x bettercap']
    stopProcess.running = false
    stopProcess.running = true
    root.connStatus = "offline"
    root.clearConnectionState()
    refreshSoonTimer.restart()
  }

  function startBettercapTerminal() {
    var iface = Logic.isSafeInterfaceName(root.interfaceName) ? root.interfaceName : "wlp0s20f3"
    startProcess.command = [
      "xdg-terminal-exec",
      "sudo",
      "bettercap",
      "-iface",
      iface,
      "-caplet",
      "http-ui"
    ]
    startProcess.running = false
    startProcess.running = true
    root.bgStarting = true
    root.bgStartAttempts = 0
    startupPollTimer.restart()
    root.setStatus(strings.t("msg.started"), false)
  }

  function clearLogs() {
    root.events = []
    root.lastEventsSig = ""
    root.resetLogScroll()
    root.runCommand("events.clear")
  }

  function copyText(value) {
    var safeVal = Logic.cleanText(value, 160)
    if (safeVal === "") return
    copyProcess.command = ["wl-copy", "--", safeVal]
    copyProcess.running = false
    copyProcess.running = true
    root.setStatus(strings.t("msg.copied").arg(safeVal), false)
  }

  function copyIp(ip) {
    root.copyText(ip)
  }

  function openWebUi() {
    openUiProcess.command = ["xdg-open", root.safeUiUrl()]
    openUiProcess.running = false
    openUiProcess.running = true
  }

  function statusLabel() {
    if (root.connStatus === "connected") return strings.t("status.connected")
    if (root.connStatus === "auth_error") return strings.t("status.authError")
    if (root.connStatus === "connecting") return strings.t("status.connecting")
    return strings.t("status.offline")
  }

  function tagColor(category) {
    if (category === "dns") return Qt.rgba(0.35, 0.72, 1.0, 0.22)
    if (category === "http") return Qt.rgba(0.3, 0.85, 0.55, 0.22)
    if (category === "sniff") return Qt.rgba(0.95, 0.72, 0.25, 0.22)
    if (category === "endpoint") return Qt.rgba(0.7, 0.52, 0.98, 0.22)
    if (category === "arp") return Qt.rgba(0.95, 0.42, 0.42, 0.22)
    return Util.alpha(Commons.Color.popups.text, 0.12)
  }

  function buildTooltip() {
    if (root.connStatus === "connected") {
      return Logic.neutralizeMarkup(
        strings.t("tooltip.connected").arg(Commons.I18n.formatNumber(root.deviceCount))
      )
    }
    if (root.connStatus === "auth_error") {
      return Logic.neutralizeMarkup(strings.t("tooltip.authError"))
    }
    return Logic.neutralizeMarkup(strings.t("tooltip.offline"))
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
  }

  component SlimScrollBar: Controls.ScrollBar {
    id: sb
    property var wheel: null
    property bool activeScroll: false

    policy: Controls.ScrollBar.AsNeeded
    hoverEnabled: true
    minimumSize: 0.14
    implicitWidth: Style.space(9)
    padding: Style.space(2)
    z: 10

    onPressedChanged: {
      if (pressed && sb.wheel) sb.wheel.stop()
    }

    background: Item {}

    contentItem: Item {
      implicitWidth: Style.space(5)

      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        anchors.right: LayoutMirroring.enabled ? undefined : parent.right
        anchors.left: LayoutMirroring.enabled ? parent.left : undefined
        height: parent.height
        width: (sb.hovered || sb.pressed) ? Style.space(5) : Style.space(3)
        radius: width / 2
        color: Util.alpha(
          Commons.Color.popups.text,
          sb.pressed ? 0.56 : (sb.hovered ? 0.40 : (sb.activeScroll ? 0.34 : 0.18))
        )
        opacity: sb.size < 0.999 ? 1 : 0

        Behavior on width {
          NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
        }
        Behavior on color {
          ColorAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
        }
        Behavior on opacity {
          NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
        }
      }
    }
  }

  component EdgeFade: Rectangle {
    id: fade
    property bool topEdge: true
    property bool shown: false
    property real fadeHeight: Style.space(18)

    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: fade.topEdge ? parent.top : undefined
    anchors.bottom: fade.topEdge ? undefined : parent.bottom
    height: fade.fadeHeight
    opacity: fade.shown ? 1 : 0
    z: 5

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
    }

    gradient: Gradient {
      GradientStop {
        position: 0.0
        color: fade.topEdge
          ? Util.alpha(Commons.Color.popups.background, 0.94)
          : Util.alpha(Commons.Color.popups.background, 0.0)
      }
      GradientStop {
        position: 1.0
        color: fade.topEdge
          ? Util.alpha(Commons.Color.popups.background, 0.0)
          : Util.alpha(Commons.Color.popups.background, 0.94)
      }
    }
  }

  component ActionChip: Rectangle {
    id: chip
    property string label: ""
    property bool active: false
    property bool danger: false
    signal clicked()

    implicitHeight: Style.space(26)
    implicitWidth: chipLabel.implicitWidth + Style.space(14)
    radius: Style.cornerRadius
    color: chip.active
      ? Commons.Color.accent
      : (chipMouse.containsMouse
        ? Util.alpha(Commons.Color.popups.text, 0.14)
        : Util.alpha(Commons.Color.popups.text, 0.07))
    border.width: 1
    border.color: chip.active
      ? Commons.Color.accent
      : Util.alpha(Commons.Color.popups.text, 0.12)

    Behavior on color {
      ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
    }

    PlainText {
      id: chipLabel
      anchors.centerIn: parent
      text: chip.label
      font.pixelSize: Style.font.caption
      font.bold: chip.active
      color: chip.active
        ? Commons.Color.popups.background
        : (chip.danger ? Commons.Color.urgent : Commons.Color.popups.text)
    }

    MouseArea {
      id: chipMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: chip.clicked()
    }
  }

  component TabButton: Rectangle {
    id: tabBtn
    property string label: ""
    property bool selected: false
    signal clicked()

    Layout.fillWidth: true
    implicitHeight: Style.space(28)
    radius: Style.cornerRadius
    color: tabBtn.selected
      ? Commons.Color.accent
      : (tabMouse.containsMouse
        ? Util.alpha(Commons.Color.popups.text, 0.11)
        : Util.alpha(Commons.Color.popups.text, 0.05))

    Behavior on color {
      ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
    }

    PlainText {
      anchors.centerIn: parent
      text: tabBtn.label
      font.pixelSize: Style.font.caption
      font.bold: tabBtn.selected
      color: tabBtn.selected ? Commons.Color.popups.background : Commons.Color.popups.text
    }

    MouseArea {
      id: tabMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: tabBtn.clicked()
    }
  }

  component ModuleCard: Rectangle {
    id: modCard
    property string modName: ""
    property string summary: ""
    property bool running: false
    property bool danger: false
    signal toggleClicked()
    default property alias bodyContent: modBody.children

    readonly property bool isExpanded: root.expandedModuleKey === modCard.modName

    width: parent ? parent.width : 0
    implicitHeight: modCardCol.implicitHeight
    radius: Style.cornerRadius
    color: modCard.isExpanded
      ? Util.alpha(Commons.Color.popups.text, 0.08)
      : Util.alpha(Commons.Color.popups.text, 0.05)
    border.width: modCard.isExpanded ? 1 : 0
    border.color: Util.alpha(Commons.Color.accent, 0.45)

    Behavior on color {
      ColorAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic }
    }

    Column {
      id: modCardCol
      width: parent.width

      Item {
        width: parent.width
        implicitHeight: Style.space(34)

        MouseArea {
          anchors.fill: parent
          cursorShape: Qt.PointingHandCursor
          onClicked: root.toggleModuleExpanded(modCard.modName)
        }

        RowLayout {
          anchors.fill: parent
          anchors.leftMargin: Style.space(10)
          anchors.rightMargin: Style.space(6)
          spacing: Style.space(6)

          PlainText {
            opacity: modCard.isExpanded ? 0.9 : 0.55
            font.pixelSize: Math.max(9, Style.font.caption - 1)
            text: modCard.isExpanded ? "▾" : "▸"
          }

          PlainText {
            text: modCard.modName
            font.pixelSize: Style.font.caption
            font.bold: modCard.running
          }

          Rectangle {
            radius: Style.cornerRadius
            implicitHeight: Style.space(17)
            implicitWidth: modBadgeText.implicitWidth + Style.space(9)
            color: modCard.running
              ? (modCard.danger ? Qt.rgba(0.95, 0.42, 0.42, 0.28) : Qt.rgba(0.2, 0.8, 0.4, 0.24))
              : Util.alpha(Commons.Color.popups.text, 0.08)

            PlainText {
              id: modBadgeText
              anchors.centerIn: parent
              text: modCard.running ? strings.t("status.running") : strings.t("status.stopped")
              font.pixelSize: Math.max(9, Style.font.caption - 1)
            }
          }

          PlainText {
            visible: modCard.summary !== ""
            Layout.fillWidth: true
            elide: Text.ElideRight
            opacity: 0.58
            font.pixelSize: Math.max(9, Style.font.caption - 1)
            text: modCard.summary
          }

          Item { visible: modCard.summary === ""; Layout.fillWidth: true }

          ActionChip {
            implicitHeight: Style.space(22)
            label: modCard.running ? strings.t("action.stop") : strings.t("action.startMod")
            active: !modCard.running
            danger: modCard.running
            onClicked: modCard.toggleClicked()
          }
        }
      }

      Column {
        id: modBody
        visible: modCard.isExpanded
        width: parent.width
        leftPadding: Style.space(10)
        rightPadding: Style.space(10)
        bottomPadding: Style.space(9)
        spacing: Style.space(6)
      }
    }
  }

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Process { id: copyProcess }
  Process { id: openUiProcess }
  Process { id: startProcess }
  Process {
    id: stopProcess
    onExited: {
      refreshSoonTimer.restart()
    }
  }

  Process {
    id: deepProbeProcess
    stdout: StdioCollector {
      onStreamFinished: {
        root.probeBusy = false
        var raw = String(this.text || "").trim()
        if (raw === "") {
          root.setStatus(strings.t("msg.probeDone").arg("0"), false)
          return
        }
        try {
          var parsed = JSON.parse(raw)
          var byIp = parsed && parsed.byIp ? parsed.byIp : {}
          var found = root.mergeDeviceHints(byIp) || 0
          root.setStatus(strings.t("msg.probeDone").arg(Commons.I18n.formatNumber(found)), false)
        } catch (e) {
          root.setStatus(strings.t("msg.commandErr").arg("probe parse error"), true)
        }
      }
    }
    onExited: root.probeBusy = false
  }

  Process {
    id: ouiLookupProcess
    stdout: StdioCollector {
      onStreamFinished: {
        root.ouiBusy = false
        var text = String(this.text || "")
        if (text === "") return
        var lines = text.split(/\r?\n/)
        var nextCache = ({})
        for (var k in root.ouiCache) nextCache[k] = root.ouiCache[k]
        var changed = false
        for (var i = 0; i < lines.length; i++) {
          var idx = lines[i].indexOf("\t")
          if (idx <= 0) continue
          var prefix = lines[i].slice(0, idx).trim().toUpperCase()
          var vendor = Logic.cleanText(lines[i].slice(idx + 1), 96)
          if (/^[0-9A-F]{6}$/.test(prefix) && vendor !== "") {
            nextCache[prefix] = vendor
            changed = true
          }
        }
        if (changed) {
          root.ouiCache = nextCache
          var updated = root.applyOuiFallback(root.hosts)
          var newSig = Logic.hostsSignature(updated)
          if (newSig !== root.lastHostsSig) {
            root.deviceRememberedY = deviceList.visible ? Math.max(0, deviceList.contentY) : root.deviceRememberedY
            root.deviceRestoring = true
            root.lastHostsSig = newSig
            root.hosts = updated
            Qt.callLater(root.restoreDeviceScroll)
          }
        }
      }
    }
    onExited: root.ouiBusy = false
  }

  Process {
    id: capCheckProcess
    command: ["getcap", "/usr/bin/bettercap"]
    stdout: StdioCollector {
      onStreamFinished: {
        var out = String(this.text || "")
        var hasRaw = out.indexOf("cap_net_raw") !== -1
        var hasAdmin = out.indexOf("cap_net_admin") !== -1
        var hasBind = out.indexOf("cap_net_bind_service") !== -1
        if (hasRaw && hasAdmin && hasBind) {
          root.bgCapStatus = "ready"
        } else if (hasRaw && hasAdmin) {
          root.bgCapStatus = "needs_bind"
        } else {
          root.bgCapStatus = "missing"
        }
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0 && root.bgCapStatus === "unknown") {
        root.bgCapStatus = "missing"
      }
    }
  }

  Timer {
    id: arpRestartTimer
    interval: 900
    repeat: false
    onTriggered: {
      if (root.pendingArpCmd !== "") {
        var cmd = root.pendingArpCmd
        root.pendingArpCmd = ""
        root.setPendingModule("arp.spoof", true, 2200)
        root.setPendingModule("net.recon", true, 2200)
        root.runCommand(cmd)
      }
    }
  }

  Timer {
    id: startupPollTimer
    interval: 650
    repeat: true
    running: false
    onTriggered: {
      root.bgStartAttempts += 1
      root.fetchSession()
      if (root.isConnected) {
        root.bgStarting = false
        stop()
        return
      }
      if (root.bgStartAttempts >= 16) {
        root.bgStarting = false
        stop()
        root.setStatus(strings.t("msg.bgFailed"), true)
      }
    }
  }

  Timer {
    id: pollTimer
    interval: Math.max(1, root.refreshSeconds) * 1000
    repeat: true
    running: root.popupOpen
    onTriggered: root.refreshAll()
  }

  Timer {
    id: refreshSoonTimer
    interval: 450
    repeat: false
    onTriggered: root.refreshAll()
  }

  Timer {
    id: statusClearTimer
    interval: 4000
    repeat: false
    onTriggered: root.statusMessage = ""
  }

  Timer {
    id: ecoPauseTimer
    interval: 5000
    repeat: false
    onTriggered: root.pauseIdleProbing()
  }

  Timer {
    id: stopDaemonTimer
    interval: 250
    repeat: false
    onTriggered: root.terminateBettercapProcess()
  }

  onPopupOpenChanged: {
    if (root.popupOpen) {
      ecoPauseTimer.stop()
      if (!root.isConnected) root.checkCapabilities()
      else root.resumeIdleProbing()
      root.refreshAll()
    } else {
      root.stopAllScrollAnimations()
      if (root.ecoMode && root.isConnected) {
        ecoPauseTimer.restart()
      }
    }
  }

  onActiveTabChanged: {
    root.stopAllScrollAnimations()
    root.hoveredDeviceIndex = -1
    if (root.activeTab === "logs" && root.isConnected) {
      root.fetchEvents()
      if (root.logRememberedY > Style.space(12)) {
        root.logRestoring = true
        Qt.callLater(root.restoreLogScroll)
      }
    } else if (root.activeTab === "devices" && root.deviceRememberedY > 0) {
      root.deviceRestoring = true
      Qt.callLater(root.restoreDeviceScroll)
    }
  }

  onSearchQueryChanged: root.resetDeviceScroll()
  onLogCategoryChanged: root.resetLogScroll()
  onLogSearchQueryChanged: root.resetLogScroll()

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    active: root.connStatus === "auth_error"
    text: root.isConnected
      ? (root.barIcon + " " + Commons.I18n.formatNumber(root.deviceCount))
      : root.barIcon
    tooltipText: root.buildTooltip()
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.refreshAll()
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(520))
    contentHeight: popup.fittedContentHeight(contentColumn.implicitHeight, Style.space(580))

    Column {
      id: contentColumn
      width: parent.width
      spacing: Style.space(10)

      // Header row
      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          text: strings.t("title")
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }

        Rectangle {
          radius: Style.cornerRadius
          implicitHeight: Style.space(18)
          implicitWidth: badgeText.implicitWidth + Style.space(10)
          color: root.isConnected
            ? Qt.rgba(0.2, 0.8, 0.4, 0.22)
            : (root.connStatus === "auth_error" ? Qt.rgba(0.95, 0.35, 0.35, 0.22) : Util.alpha(Commons.Color.popups.text, 0.08))

          PlainText {
            id: badgeText
            anchors.centerIn: parent
            text: root.statusLabel()
            font.pixelSize: Math.max(9, Style.font.caption - 1)
          }
        }

        PlainText {
          visible: root.isConnected && root.ifaceName !== ""
          opacity: 0.65
          font.pixelSize: Style.font.caption
          text: root.ifaceName + (root.ifaceIp !== "" ? (" · " + root.ifaceIp) : "")
            + (root.gatewayIp !== "" ? (" · GW " + root.gatewayIp) : "")
        }

        Item { Layout.fillWidth: true }

        ActionChip {
          visible: root.isConnected
          label: strings.t("action.eco")
          active: root.ecoMode
          onClicked: root.toggleEcoMode()
        }

        ActionChip {
          label: strings.t("action.refresh")
          onClicked: root.refreshAll()
        }

        ActionChip {
          visible: root.isConnected
          label: strings.t("action.openUi")
          onClicked: root.openWebUi()
        }

        ActionChip {
          visible: root.isConnected
          label: strings.t("action.stop")
          danger: true
          onClicked: root.stopBettercapDaemon()
        }
      }

      // Offline / Auth error state
      Column {
        visible: !root.isConnected
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          width: parent.width
          wrapMode: Text.WordWrap
          opacity: 0.82
          font.pixelSize: Style.font.caption
          text: root.connStatus === "auth_error"
            ? strings.t("empty.authError")
            : (root.bgCapStatus === "ready"
              ? strings.t("empty.offlineBg")
              : strings.t("empty.offline"))
        }

        // One-time capability setup hint for sudo-less background run
        Rectangle {
          visible: root.connStatus !== "auth_error" && root.bgCapStatus !== "ready" && root.bgCapStatus !== "unknown"
          width: parent.width
          radius: Style.cornerRadius
          color: Util.alpha(Commons.Color.popups.text, 0.05)
          border.width: 1
          border.color: Util.alpha(Commons.Color.popups.text, 0.1)
          implicitHeight: capHintCol.implicitHeight + Style.space(14)

          Column {
            id: capHintCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Style.space(8)
            spacing: Style.space(5)

            PlainText {
              width: parent.width
              wrapMode: Text.WordWrap
              opacity: 0.85
              font.pixelSize: Math.max(9, Style.font.caption - 1)
              text: root.bgCapStatus === "needs_bind"
                ? strings.t("empty.needsBind")
                : strings.t("empty.needsCaps")
            }

            PlainText {
              width: parent.width
              wrapMode: Text.WrapAnywhere
              opacity: 0.72
              font.pixelSize: Math.max(9, Style.font.caption - 2)
              text: root.setupCapCmd
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              ActionChip {
                label: strings.t("action.copySetup")
                onClicked: root.copyText(root.setupCapCmd)
              }

              ActionChip {
                label: strings.t("action.checkAgain")
                onClicked: root.checkCapabilities()
              }
            }
          }
        }

        // Feedback message while starting/copying in offline view
        PlainText {
          visible: root.statusMessage !== ""
          width: parent.width
          wrapMode: Text.WordWrap
          font.pixelSize: Style.font.caption
          color: root.statusIsError ? Commons.Color.urgent : Commons.Color.popups.text
          opacity: root.statusIsError ? 1.0 : 0.85
          text: root.statusMessage
        }

        Flow {
          visible: root.connStatus !== "auth_error"
          width: parent.width
          spacing: Style.space(6)

          ActionChip {
            visible: root.bgCapStatus === "ready"
            label: root.bgStarting ? strings.t("status.starting") : strings.t("action.startBg")
            active: true
            onClicked: if (!root.bgStarting) root.startBettercapBackground()
          }

          ActionChip {
            label: root.bgCapStatus === "ready" ? strings.t("action.startTerminal") : strings.t("action.start")
            active: root.bgCapStatus !== "ready"
            onClicked: root.startBettercapTerminal()
          }
        }
      }

      // Connected tabbed UI
      Column {
        visible: root.isConnected
        width: parent.width
        spacing: Style.space(10)

        // Navigation tabs
        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          TabButton {
            label: strings.t("tab.devices") + " (" + Commons.I18n.formatNumber(root.deviceCount) + ")"
            selected: root.activeTab === "devices"
            onClicked: root.activeTab = "devices"
          }

          TabButton {
            label: root.events.length > 0
              ? (strings.t("tab.logs") + " (" + Commons.I18n.formatNumber(root.events.length) + ")")
              : strings.t("tab.logs")
            selected: root.activeTab === "logs"
            onClicked: root.activeTab = "logs"
          }

          TabButton {
            label: strings.t("tab.modules")
            selected: root.activeTab === "modules"
            onClicked: root.activeTab = "modules"
          }
        }

        // Status message feedback
        PlainText {
          visible: root.statusMessage !== ""
          width: parent.width
          wrapMode: Text.WordWrap
          font.pixelSize: Style.font.caption
          color: root.statusIsError ? Commons.Color.urgent : Commons.Color.popups.text
          opacity: root.statusIsError ? 1.0 : 0.85
          text: root.statusMessage
        }

        // TAB 1: DEVICES
        Column {
          visible: root.activeTab === "devices"
          width: parent.width
          spacing: Style.space(6)

          RowLayout {
            width: parent.width
            spacing: Style.space(6)

            TextField {
              id: searchInput
              Layout.fillWidth: true
              placeholderText: strings.t("placeholder.search")
              text: root.searchQuery
              onTextChanged: root.searchQuery = text
            }

            ActionChip {
              label: "net.recon"
              active: Boolean(root.modules["net.recon"])
              onClicked: root.toggleModule("net.recon")
            }

            ActionChip {
              label: "net.probe"
              active: Boolean(root.modules["net.probe"])
              onClicked: root.toggleModule("net.probe")
            }

            ActionChip {
              label: root.probeBusy ? strings.t("status.probing") : strings.t("action.deepProbe")
              active: root.probeBusy
              onClicked: root.runDeepProbe("")
            }

            ActionChip {
              label: strings.t("action.rescan")
              onClicked: root.rescanDevices()
            }
          }

          PlainText {
            visible: root.filteredHosts.length === 0
            width: parent.width
            wrapMode: Text.WordWrap
            opacity: 0.7
            font.pixelSize: Style.font.caption
            text: root.hosts.length === 0 ? strings.t("empty.noDevices") : strings.t("empty.noMatch")
          }

          Item {
            id: deviceListWrap
            visible: root.filteredHosts.length > 0
            width: parent.width
            height: root.deviceListHeight

            PointerMoveGate {
              id: devicePointerGate
              referenceItem: deviceList
            }

            ListView {
              id: deviceList
              anchors.fill: parent
              clip: true
              spacing: Style.space(4)
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.VerticalFlick
              interactive: contentHeight > height
              cacheBuffer: Style.space(420)
              model: root.filteredHosts

              onContentYChanged: {
                if (!root.deviceRestoring && (moving || dragging || deviceWheel.activeScroll)) {
                  root.deviceRememberedY = Math.max(0, contentY)
                }
              }

              Controls.ScrollBar.vertical: SlimScrollBar {
                id: deviceScrollBar
                wheel: deviceWheel
                activeScroll: deviceWheel.activeScroll || deviceList.moving || deviceList.dragging
                onPressedChanged: if (!pressed) root.deviceRememberedY = Math.max(0, deviceList.contentY)
              }

              SmoothWheel {
                id: deviceWheel
                flickable: deviceList
                onScrolled: {
                  root.deviceRememberedY = Math.max(0, deviceList.contentY)
                  devicePointerGate.reset()
                  root.hoveredDeviceIndex = -1
                }
              }

              delegate: Rectangle {
                id: deviceRow
                required property var modelData
                required property int index
                readonly property string rowKey: root.deviceKey(deviceRow.modelData)
                readonly property bool isHovered: root.hoveredDeviceIndex === index
                readonly property bool isExpanded: root.expandedDeviceKey !== "" && root.expandedDeviceKey === deviceRow.rowKey
                readonly property string staleText: root.hostStaleMap[deviceRow.rowKey] || ""
                readonly property bool isStale: deviceRow.staleText !== ""
                readonly property var hint: root.deviceHints[deviceRow.modelData.ip] || null
                readonly property string hintBadge: deviceRow.hint
                  ? (deviceRow.hint.model || deviceRow.hint.os || (deviceRow.hint.services && deviceRow.hint.services.length > 0 ? deviceRow.hint.services[0] : ""))
                  : ""
                readonly property bool hasSafeIp: Logic.isSafeIp(deviceRow.modelData.ip)
                readonly property bool hasSafeMac: Logic.isSafeMac(deviceRow.modelData.mac)
                readonly property bool isSniffTarget: deviceRow.hasSafeIp && Boolean(root.modules["net.sniff"]) && root.sniffTargetIp === deviceRow.modelData.ip
                readonly property bool isArpTarget: deviceRow.hasSafeIp && Boolean(root.modules["arp.spoof"]) && root.arpTargetIp === deviceRow.modelData.ip

                width: Math.max(0, deviceList.width - (deviceList.interactive ? Style.space(10) : 0))
                implicitHeight: rowOuterCol.implicitHeight
                radius: Style.cornerRadius
                opacity: deviceRow.isStale && !deviceRow.isExpanded && !deviceRow.isHovered ? 0.54 : 1.0
                color: deviceRow.isExpanded
                  ? Util.alpha(Commons.Color.popups.text, 0.085)
                  : (deviceRow.isHovered
                    ? Util.alpha(Commons.Color.popups.text, 0.11)
                    : Util.alpha(Commons.Color.popups.text, deviceRow.isStale ? 0.03 : 0.05))
                border.width: deviceRow.isExpanded ? 1 : 0
                border.color: Util.alpha(Commons.Color.accent, 0.5)

                Behavior on opacity {
                  NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
                }

                Behavior on color {
                  ColorAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic }
                }

                Column {
                  id: rowOuterCol
                  width: parent.width

                  // Clickable header (left-click: toggle actions, right-click: quick copy IP)
                  Item {
                    id: deviceHeader
                    width: parent.width
                    implicitHeight: rowCol.implicitHeight + Style.space(12)

                    Column {
                      id: rowCol
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      anchors.margins: Style.space(8)
                      spacing: Style.space(2)

                      RowLayout {
                        width: parent.width
                        spacing: Style.space(6)

                        PlainText {
                          text: deviceRow.modelData.ip !== "" ? deviceRow.modelData.ip : deviceRow.modelData.mac
                          font.bold: true
                          font.pixelSize: Style.font.caption
                        }

                        PlainText {
                          visible: deviceRow.modelData.hostname !== ""
                          Layout.fillWidth: true
                          elide: Text.ElideRight
                          opacity: 0.88
                          font.pixelSize: Style.font.caption
                          text: deviceRow.modelData.hostname
                        }

                        Item { visible: deviceRow.modelData.hostname === ""; Layout.fillWidth: true }

                        Rectangle {
                          visible: Boolean(deviceRow.modelData.modelLabel) || deviceRow.hintBadge !== ""
                          radius: Style.cornerRadius
                          implicitHeight: Style.space(16)
                          implicitWidth: modelBadgeText.implicitWidth + Style.space(8)
                          color: deviceRow.modelData.modelLabel
                            ? Qt.rgba(0.35, 0.72, 1.0, 0.22)
                            : Qt.rgba(0.45, 0.85, 0.72, 0.18)

                          PlainText {
                            id: modelBadgeText
                            anchors.centerIn: parent
                            text: deviceRow.modelData.modelLabel || deviceRow.hintBadge
                            font.bold: Boolean(deviceRow.modelData.modelLabel)
                            font.pixelSize: Math.max(8, Style.font.caption - 2)
                          }
                        }

                        Rectangle {
                          visible: deviceRow.isStale
                          radius: Style.cornerRadius
                          implicitHeight: Style.space(16)
                          implicitWidth: staleBadgeText.implicitWidth + Style.space(8)
                          color: Util.alpha(Commons.Color.popups.text, 0.1)

                          PlainText {
                            id: staleBadgeText
                            anchors.centerIn: parent
                            opacity: 0.72
                            text: strings.t("status.idle").arg(deviceRow.staleText)
                            font.pixelSize: Math.max(8, Style.font.caption - 2)
                          }
                        }

                        Rectangle {
                          visible: deviceRow.isSniffTarget
                          radius: Style.cornerRadius
                          implicitHeight: Style.space(16)
                          implicitWidth: sniffBadgeText.implicitWidth + Style.space(8)
                          color: Qt.rgba(0.95, 0.72, 0.25, 0.24)

                          PlainText {
                            id: sniffBadgeText
                            anchors.centerIn: parent
                            text: "SNIFF"
                            font.bold: true
                            font.pixelSize: Math.max(8, Style.font.caption - 2)
                          }
                        }

                        Rectangle {
                          visible: deviceRow.isArpTarget
                          radius: Style.cornerRadius
                          implicitHeight: Style.space(16)
                          implicitWidth: arpBadgeText.implicitWidth + Style.space(8)
                          color: Qt.rgba(0.95, 0.42, 0.42, 0.26)

                          PlainText {
                            id: arpBadgeText
                            anchors.centerIn: parent
                            text: "ARP"
                            font.bold: true
                            font.pixelSize: Math.max(8, Style.font.caption - 2)
                          }
                        }

                        PlainText {
                          opacity: deviceRow.isExpanded ? 0.9 : (deviceRow.isHovered ? 0.7 : 0.4)
                          font.pixelSize: Math.max(9, Style.font.caption - 1)
                          text: deviceRow.isExpanded ? "▾" : "▸"
                        }
                      }

                      RowLayout {
                        width: parent.width
                        spacing: Style.space(8)

                        PlainText {
                          opacity: 0.65
                          font.pixelSize: Math.max(9, Style.font.caption - 1)
                          text: deviceRow.modelData.mac
                        }

                        PlainText {
                          Layout.fillWidth: true
                          elide: Text.ElideRight
                          opacity: (deviceRow.modelData.vendorShort || "") !== "" ? 0.62 : 0.45
                          font.pixelSize: Math.max(9, Style.font.caption - 1)
                          text: {
                            var vs = deviceRow.modelData.vendorShort || ""
                            var h = deviceRow.hint
                            if (vs !== "") return vs
                            if (h && h.vendor) return (deviceRow.modelData.randomizedMac ? (strings.t("device.privateMac") + " · ") : "") + h.vendor
                            if (deviceRow.modelData.randomizedMac) return strings.t("device.privateMac")
                            return ""
                          }
                        }

                        PlainText {
                          opacity: deviceRow.isHovered && !deviceRow.isExpanded ? 0.5 : 0
                          font.pixelSize: Math.max(8, Style.font.caption - 2)
                          text: strings.t("action.actionsHint")

                          Behavior on opacity {
                            NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic }
                          }
                        }
                      }
                    }

                    MouseArea {
                      id: rowMouse
                      anchors.fill: parent
                      acceptedButtons: Qt.LeftButton | Qt.RightButton
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onPositionChanged: function(mouse) {
                        if (devicePointerGate.moved(deviceHeader, mouse)) {
                          root.hoveredDeviceIndex = deviceRow.index
                        }
                      }
                      onExited: {
                        if (root.hoveredDeviceIndex === deviceRow.index) {
                          root.hoveredDeviceIndex = -1
                        }
                      }
                      onClicked: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                          root.copyIp(deviceRow.modelData.ip || deviceRow.modelData.mac)
                        } else {
                          root.toggleDeviceExpanded(deviceRow.modelData, deviceRow.index)
                        }
                      }
                    }
                  }

                  // Expandable target action drawer
                  Column {
                    visible: deviceRow.isExpanded
                    width: parent.width
                    leftPadding: Style.space(8)
                    rightPadding: Style.space(8)
                    bottomPadding: Style.space(8)
                    spacing: Style.space(6)

                    Rectangle {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      height: 1
                      color: Util.alpha(Commons.Color.popups.text, 0.1)
                    }

                    PlainText {
                      visible: Boolean(deviceRow.modelData.rawModel || deviceRow.modelData.vendor || deviceRow.modelData.portsText || deviceRow.hint)
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      wrapMode: Text.WordWrap
                      opacity: 0.62
                      font.pixelSize: Math.max(8, Style.font.caption - 2)
                      text: {
                        var parts = []
                        if (deviceRow.modelData.rawModel) parts.push("model: " + deviceRow.modelData.rawModel)
                        if (deviceRow.modelData.vendor) parts.push(deviceRow.modelData.vendor)
                        if (deviceRow.modelData.portsText) parts.push("ports: " + deviceRow.modelData.portsText)
                        var h = deviceRow.hint
                        if (h) {
                          if (h.name) parts.push("name: " + h.name)
                          if (h.model) parts.push("hint: " + h.model)
                          if (h.os && h.os !== h.model) parts.push("os: " + h.os)
                          if (h.services && h.services.length > 0) parts.push("svc: " + h.services.join(", "))
                          if (h.sources && h.sources.length > 0) parts.push("via: " + h.sources.join(","))
                        }
                        return parts.join(" · ")
                      }
                    }

                    Flow {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(5)

                      ActionChip {
                        visible: deviceRow.hasSafeIp
                        label: deviceRow.isSniffTarget ? strings.t("action.stopSniff") : strings.t("action.sniffHost")
                        active: deviceRow.isSniffTarget
                        onClicked: root.toggleSniffTarget(deviceRow.modelData.ip)
                      }

                      ActionChip {
                        visible: deviceRow.isSniffTarget
                        label: strings.t("action.sniffAll")
                        onClicked: root.clearSniffFilter()
                      }

                      ActionChip {
                        visible: deviceRow.hasSafeIp
                        label: deviceRow.isArpTarget ? strings.t("action.stopArp") : strings.t("action.arpTarget")
                        active: deviceRow.isArpTarget
                        danger: deviceRow.isArpTarget
                        onClicked: root.toggleArpTarget(deviceRow.modelData.ip)
                      }

                      ActionChip {
                        label: strings.t("action.filterLogs")
                        onClicked: root.filterLogsForDevice(deviceRow.modelData.ip, deviceRow.modelData.mac)
                      }

                      ActionChip {
                        visible: deviceRow.modelData.ip !== ""
                        label: strings.t("action.copy")
                        onClicked: root.copyIp(deviceRow.modelData.ip)
                      }

                      ActionChip {
                        visible: deviceRow.hasSafeMac
                        label: strings.t("action.copyMac")
                        onClicked: root.copyText(deviceRow.modelData.mac)
                      }

                      ActionChip {
                        visible: deviceRow.hasSafeIp && deviceRow.modelData.ip.indexOf(":") === -1
                        label: root.probeBusy ? strings.t("status.probing") : strings.t("action.deepProbe")
                        active: root.probeBusy
                        onClicked: root.runDeepProbe(deviceRow.modelData.ip)
                      }

                      ActionChip {
                        label: "net.probe"
                        active: Boolean(root.modules["net.probe"])
                        onClicked: root.toggleModule("net.probe")
                      }
                    }

                    RowLayout {
                      visible: deviceRow.hasSafeMac
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      TextField {
                        id: aliasInput
                        Layout.fillWidth: true
                        placeholderText: deviceRow.modelData.randomizedMac
                          ? strings.t("placeholder.aliasRandom")
                          : strings.t("placeholder.alias")
                        text: deviceRow.modelData.alias || ""
                        onAccepted: root.setDeviceAlias(deviceRow.modelData.mac, aliasInput.text)
                        Keys.onEscapePressed: root.expandedDeviceKey = ""
                      }

                      ActionChip {
                        label: strings.t("action.saveAlias")
                        onClicked: root.setDeviceAlias(deviceRow.modelData.mac, aliasInput.text)
                      }

                      ActionChip {
                        visible: (deviceRow.modelData.alias || "") !== ""
                        label: strings.t("action.clear")
                        danger: true
                        onClicked: {
                          aliasInput.text = ""
                          root.setDeviceAlias(deviceRow.modelData.mac, "")
                        }
                      }
                    }

                    RowLayout {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      TextField {
                        id: targetCmdInput
                        Layout.fillWidth: true
                        placeholderText: strings.t("placeholder.targetCmd").arg(deviceRow.modelData.ip || deviceRow.modelData.mac)
                        onAccepted: {
                          root.runTargetCommand(targetCmdInput.text, deviceRow.modelData.ip, deviceRow.modelData.mac)
                          targetCmdInput.text = ""
                        }
                        Keys.onEscapePressed: root.expandedDeviceKey = ""
                      }

                      ActionChip {
                        label: strings.t("action.run")
                        onClicked: {
                          root.runTargetCommand(targetCmdInput.text, deviceRow.modelData.ip, deviceRow.modelData.mac)
                          targetCmdInput.text = ""
                        }
                      }
                    }
                  }
                }
              }
            }

            EdgeFade {
              topEdge: true
              shown: deviceList.interactive && deviceList.contentY > 2
            }

            EdgeFade {
              topEdge: false
              shown: deviceList.interactive && deviceList.contentY < Math.max(0, deviceList.contentHeight - deviceList.height - 2)
            }
          }
        }

        // TAB 2: CLEAN LOG VIEWER (net.sniff / events)
        Column {
          visible: root.activeTab === "logs"
          width: parent.width
          spacing: Style.space(6)

          RowLayout {
            width: parent.width
            spacing: Style.space(6)

            Flow {
              Layout.fillWidth: true
              spacing: Style.space(4)

              ActionChip {
                label: strings.t("filter.all")
                active: root.logCategory === "all"
                onClicked: root.logCategory = "all"
              }
              ActionChip {
                label: strings.t("filter.sniff")
                active: root.logCategory === "sniff"
                onClicked: root.logCategory = "sniff"
              }
              ActionChip {
                label: strings.t("filter.endpoint")
                active: root.logCategory === "endpoint"
                onClicked: root.logCategory = "endpoint"
              }
              ActionChip {
                label: strings.t("filter.dns")
                active: root.logCategory === "dns"
                onClicked: root.logCategory = "dns"
              }
              ActionChip {
                label: strings.t("filter.http")
                active: root.logCategory === "http"
                onClicked: root.logCategory = "http"
              }
              ActionChip {
                label: strings.t("filter.sys")
                active: root.logCategory === "sys"
                onClicked: root.logCategory = "sys"
              }
            }
          }

          RowLayout {
            width: parent.width
            spacing: Style.space(6)

            TextField {
              id: logSearchInput
              Layout.fillWidth: true
              placeholderText: strings.t("placeholder.logSearch")
              text: root.logSearchQuery
              onTextChanged: root.logSearchQuery = text
            }

            ActionChip {
              label: root.logsPaused ? strings.t("action.resume") : strings.t("action.pause")
              active: root.logsPaused
              onClicked: {
                root.logsPaused = !root.logsPaused
                if (!root.logsPaused) root.fetchEvents()
              }
            }

            ActionChip {
              label: strings.t("action.clear")
              onClicked: root.clearLogs()
            }
          }

          PlainText {
            visible: root.filteredEvents.length === 0
            width: parent.width
            wrapMode: Text.WordWrap
            opacity: 0.7
            font.pixelSize: Style.font.caption
            text: root.events.length === 0 ? strings.t("empty.noLogs") : strings.t("empty.noLogMatch")
          }

          Item {
            id: logListWrap
            visible: root.filteredEvents.length > 0
            width: parent.width
            height: Style.space(300)

            ListView {
              id: logList
              anchors.fill: parent
              clip: true
              spacing: Style.space(4)
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.VerticalFlick
              interactive: contentHeight > height
              cacheBuffer: Style.space(520)
              model: root.filteredEvents

              onContentYChanged: {
                if (root.logRestoring) return
                var y = Math.max(0, contentY)
                if (moving || dragging || logWheel.activeScroll) {
                  root.logRememberedY = y
                }
                if (y <= Style.space(12)) {
                  root.unseenLogCount = 0
                }
              }

              Controls.ScrollBar.vertical: SlimScrollBar {
                id: logScrollBar
                wheel: logWheel
                activeScroll: logWheel.activeScroll || logList.moving || logList.dragging
                onPressedChanged: if (!pressed) root.logRememberedY = Math.max(0, logList.contentY)
              }

              SmoothWheel {
                id: logWheel
                flickable: logList
                onScrolled: {
                  var y = Math.max(0, logList.contentY)
                  root.logRememberedY = y
                  if (y <= Style.space(12)) root.unseenLogCount = 0
                }
              }

              delegate: Rectangle {
                required property var modelData
                width: Math.max(0, logList.width - (logList.interactive ? Style.space(10) : 0))
                implicitHeight: logRow.implicitHeight + Style.space(8)
                radius: Style.cornerRadius
                color: Util.alpha(Commons.Color.popups.text, 0.045)

                RowLayout {
                  id: logRow
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.margins: Style.space(7)
                  spacing: Style.space(7)

                  PlainText {
                    Layout.alignment: Qt.AlignTop
                    opacity: 0.55
                    font.pixelSize: Math.max(9, Style.font.caption - 1)
                    text: modelData.time
                  }

                  Rectangle {
                    Layout.alignment: Qt.AlignTop
                    radius: Style.cornerRadius
                    implicitHeight: Style.space(16)
                    implicitWidth: Math.max(Style.space(36), evTagText.implicitWidth + Style.space(8))
                    color: root.tagColor(modelData.category)

                    PlainText {
                      id: evTagText
                      anchors.centerIn: parent
                      font.pixelSize: Math.max(9, Style.font.caption - 2)
                      font.bold: true
                      text: modelData.shortTag
                    }
                  }

                  PlainText {
                    Layout.fillWidth: true
                    wrapMode: Text.WrapAnywhere
                    font.pixelSize: Style.font.caption
                    opacity: 0.92
                    text: modelData.message
                  }
                }
              }
            }

            EdgeFade {
              topEdge: true
              shown: logList.interactive && logList.contentY > 2
            }

            EdgeFade {
              topEdge: false
              shown: logList.interactive && logList.contentY < Math.max(0, logList.contentHeight - logList.height - 2)
            }

            // Floating jump-to-top pill when scrolled down
            Rectangle {
              id: jumpTopPill
              readonly property bool shown: logList.interactive && logList.contentY > Style.space(36)
              anchors.top: parent.top
              anchors.right: parent.right
              anchors.topMargin: Style.space(6)
              anchors.rightMargin: Style.space(14)
              implicitHeight: Style.space(22)
              implicitWidth: jumpTopLabel.implicitWidth + Style.space(14)
              radius: implicitHeight / 2
              z: 8
              visible: opacity > 0
              opacity: jumpTopPill.shown ? 1 : 0
              scale: jumpTopPill.shown ? 1 : 0.95
              color: root.unseenLogCount > 0
                ? Commons.Color.accent
                : Util.alpha(Commons.Color.popups.background, 0.92)
              border.width: 1
              border.color: root.unseenLogCount > 0
                ? Commons.Color.accent
                : Util.alpha(Commons.Color.popups.text, 0.22)

              Behavior on opacity {
                NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
              }
              Behavior on scale {
                NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
              }

              PlainText {
                id: jumpTopLabel
                anchors.centerIn: parent
                font.pixelSize: Math.max(9, Style.font.caption - 1)
                font.bold: true
                color: root.unseenLogCount > 0
                  ? Commons.Color.popups.background
                  : Commons.Color.popups.text
                text: root.unseenLogCount > 0
                  ? ("↑ " + strings.tn("logs.newEvents", root.unseenLogCount).arg(Commons.I18n.formatNumber(root.unseenLogCount)))
                  : ("↑ " + strings.t("action.top"))
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.unseenLogCount = 0
                  root.logAnchorKey = ""
                  root.logRememberedY = 0
                  logWheel.scrollTo(0, false)
                }
              }
            }
          }
        }

        // TAB 3: MODULES (LAN, HTTP, DNS, ARP, Other + Pinned Command Runner)
        Column {
          visible: root.activeTab === "modules"
          width: parent.width
          spacing: Style.space(10)

          Item {
            width: parent.width
            height: Math.min(modulesColumn.implicitHeight, Style.space(290))

            Flickable {
              id: modulesFlick
              anchors.fill: parent
              contentWidth: width
              contentHeight: modulesColumn.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.VerticalFlick
              interactive: contentHeight > height

              Controls.ScrollBar.vertical: SlimScrollBar {
                wheel: modulesWheel
                activeScroll: modulesWheel.activeScroll || modulesFlick.moving || modulesFlick.dragging
              }

              SmoothWheel {
                id: modulesWheel
                flickable: modulesFlick
              }

              Column {
                id: modulesColumn
                width: Math.max(0, modulesFlick.width - (modulesFlick.interactive ? Style.space(10) : 0))
                spacing: Style.space(10)

                // LAN & Recon
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  PlainText {
                    text: strings.t("section.lan")
                    opacity: 0.7
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Flow {
                    width: parent.width
                    spacing: Style.space(6)

                    ActionChip {
                      label: "net.recon"
                      active: Boolean(root.modules["net.recon"])
                      onClicked: root.toggleModule("net.recon")
                    }
                    ActionChip {
                      label: "net.probe"
                      active: Boolean(root.modules["net.probe"])
                      onClicked: root.toggleModule("net.probe")
                    }
                    ActionChip {
                      label: "net.show"
                      onClicked: root.runCommand("net.show")
                    }
                    ActionChip {
                      label: "net.clear"
                      onClicked: root.runCommand("net.clear")
                    }
                  }

                  ModuleCard {
                    modName: "net.sniff"
                    running: Boolean(root.modules["net.sniff"])
                    summary: root.envStr("net.sniff.filter", "")
                    onToggleClicked: {
                      if (running) {
                        root.stopModule("net.sniff")
                      } else {
                        root.startModuleWithVars("net.sniff", {
                          "net.sniff.filter": root.cfgSniffFilter,
                          "net.sniff.verbose": root.cfgSniffVerbose ? "true" : "false"
                        }, false)
                      }
                    }

                    Rectangle { width: parent.width - parent.leftPadding - parent.rightPadding; height: 1; color: Util.alpha(Commons.Color.popups.text, 0.08) }

                    TextField {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      placeholderText: "net.sniff.filter (cth. host 192.168.1.5)"
                      text: root.cfgSniffFilter
                      onTextChanged: root.cfgSniffFilter = text
                    }

                    Flow {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      ActionChip {
                        label: "verbose: " + (root.cfgSniffVerbose ? "true" : "false")
                        active: root.cfgSniffVerbose
                        onClicked: root.cfgSniffVerbose = !root.cfgSniffVerbose
                      }

                      ActionChip {
                        label: strings.t("action.apply")
                        onClicked: root.applyModuleVars({
                          "net.sniff.filter": root.cfgSniffFilter,
                          "net.sniff.verbose": root.cfgSniffVerbose ? "true" : "false"
                        })
                      }

                      ActionChip {
                        label: strings.t("action.applyStart")
                        active: true
                        onClicked: root.startModuleWithVars("net.sniff", {
                          "net.sniff.filter": root.cfgSniffFilter,
                          "net.sniff.verbose": root.cfgSniffVerbose ? "true" : "false"
                        }, false)
                      }
                    }
                  }
                }

                // ARP
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  PlainText {
                    text: strings.t("section.arp")
                    opacity: 0.7
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  ModuleCard {
                    modName: "arp.spoof"
                    running: Boolean(root.modules["arp.spoof"])
                    danger: true
                    summary: root.envStr("arp.spoof.targets", "")
                    onToggleClicked: {
                      if (running) {
                        root.stopModule("arp.spoof")
                      } else {
                        var t = String(root.cfgArpTargets || "").trim()
                        var vars = {
                          "arp.spoof.fullduplex": root.cfgArpFullDuplex ? "true" : "false",
                          "arp.spoof.internal": root.cfgArpInternal ? "true" : "false"
                        }
                        if (t !== "") vars["arp.spoof.targets"] = t
                        root.arpTargetIp = Logic.isSafeIp(t) ? t : ""
                        root.startModuleWithVars("arp.spoof", vars, true)
                      }
                    }

                    Rectangle { width: parent.width - parent.leftPadding - parent.rightPadding; height: 1; color: Util.alpha(Commons.Color.popups.text, 0.08) }

                    TextField {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      placeholderText: "arp.spoof.targets (cth. 192.168.1.5,192.168.1.8)"
                      text: root.cfgArpTargets
                      onTextChanged: root.cfgArpTargets = text
                    }

                    Flow {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      ActionChip {
                        label: "fullduplex: " + (root.cfgArpFullDuplex ? "true" : "false")
                        active: root.cfgArpFullDuplex
                        onClicked: root.cfgArpFullDuplex = !root.cfgArpFullDuplex
                      }

                      ActionChip {
                        label: "internal: " + (root.cfgArpInternal ? "true" : "false")
                        active: root.cfgArpInternal
                        onClicked: root.cfgArpInternal = !root.cfgArpInternal
                      }

                      ActionChip {
                        label: strings.t("action.apply")
                        onClicked: root.applyModuleVars({
                          "arp.spoof.targets": root.cfgArpTargets,
                          "arp.spoof.fullduplex": root.cfgArpFullDuplex ? "true" : "false",
                          "arp.spoof.internal": root.cfgArpInternal ? "true" : "false"
                        })
                      }

                      ActionChip {
                        label: strings.t("action.applyStart")
                        active: true
                        onClicked: {
                          var t = String(root.cfgArpTargets || "").trim()
                          root.arpTargetIp = Logic.isSafeIp(t) ? t : ""
                          root.startModuleWithVars("arp.spoof", {
                            "arp.spoof.targets": t,
                            "arp.spoof.fullduplex": root.cfgArpFullDuplex ? "true" : "false",
                            "arp.spoof.internal": root.cfgArpInternal ? "true" : "false"
                          }, true)
                        }
                      }
                    }
                  }
                }

                // HTTP / HTTPS
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  PlainText {
                    text: strings.t("section.http")
                    opacity: 0.7
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Flow {
                    width: parent.width
                    spacing: Style.space(6)

                    ActionChip {
                      label: "http.server"
                      active: Boolean(root.modules["http.server"])
                      onClicked: root.toggleModule("http.server")
                    }
                    ActionChip {
                      label: "https.server"
                      active: Boolean(root.modules["https.server"])
                      onClicked: root.toggleModule("https.server")
                    }
                  }

                  ModuleCard {
                    modName: "http.proxy"
                    running: Boolean(root.modules["http.proxy"])
                    summary: "port " + root.envStr("http.proxy.port", "8080")
                    onToggleClicked: {
                      if (running) {
                        root.stopModule("http.proxy")
                      } else {
                        root.startModuleWithVars("http.proxy", {
                          "http.proxy.port": root.cfgHttpProxyPort,
                          "http.proxy.sslstrip": root.cfgHttpSslstrip ? "true" : "false",
                          "http.proxy.script": root.cfgHttpProxyScript
                        }, false)
                      }
                    }

                    Rectangle { width: parent.width - parent.leftPadding - parent.rightPadding; height: 1; color: Util.alpha(Commons.Color.popups.text, 0.08) }

                    RowLayout {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      TextField {
                        Layout.preferredWidth: Style.space(90)
                        placeholderText: "port (8080)"
                        text: root.cfgHttpProxyPort
                        onTextChanged: root.cfgHttpProxyPort = text
                      }

                      TextField {
                        Layout.fillWidth: true
                        placeholderText: "http.proxy.script (opsional)"
                        text: root.cfgHttpProxyScript
                        onTextChanged: root.cfgHttpProxyScript = text
                      }
                    }

                    Flow {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      ActionChip {
                        label: "sslstrip: " + (root.cfgHttpSslstrip ? "true" : "false")
                        active: root.cfgHttpSslstrip
                        onClicked: root.cfgHttpSslstrip = !root.cfgHttpSslstrip
                      }

                      ActionChip {
                        label: strings.t("action.apply")
                        onClicked: root.applyModuleVars({
                          "http.proxy.port": root.cfgHttpProxyPort,
                          "http.proxy.sslstrip": root.cfgHttpSslstrip ? "true" : "false",
                          "http.proxy.script": root.cfgHttpProxyScript
                        })
                      }

                      ActionChip {
                        label: strings.t("action.applyStart")
                        active: true
                        onClicked: root.startModuleWithVars("http.proxy", {
                          "http.proxy.port": root.cfgHttpProxyPort,
                          "http.proxy.sslstrip": root.cfgHttpSslstrip ? "true" : "false",
                          "http.proxy.script": root.cfgHttpProxyScript
                        }, false)
                      }
                    }
                  }
                }

                // DNS
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  PlainText {
                    text: strings.t("section.dns")
                    opacity: 0.7
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  ModuleCard {
                    modName: "dns.proxy"
                    running: Boolean(root.modules["dns.proxy"])
                    summary: "port " + root.envStr("dns.proxy.port", "53")
                    onToggleClicked: {
                      if (running) {
                        root.stopModule("dns.proxy")
                      } else {
                        root.startModuleWithVars("dns.proxy", {
                          "dns.proxy.port": root.cfgDnsProxyPort,
                          "dns.proxy.address": root.cfgDnsProxyAddr,
                          "dns.proxy.script": root.cfgDnsProxyScript
                        }, false)
                      }
                    }

                    Rectangle { width: parent.width - parent.leftPadding - parent.rightPadding; height: 1; color: Util.alpha(Commons.Color.popups.text, 0.08) }

                    RowLayout {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      TextField {
                        Layout.preferredWidth: Style.space(80)
                        placeholderText: "port (53)"
                        text: root.cfgDnsProxyPort
                        onTextChanged: root.cfgDnsProxyPort = text
                      }

                      TextField {
                        Layout.fillWidth: true
                        placeholderText: "dns.proxy.address (opsional)"
                        text: root.cfgDnsProxyAddr
                        onTextChanged: root.cfgDnsProxyAddr = text
                      }
                    }

                    TextField {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      placeholderText: "dns.proxy.script (opsional)"
                      text: root.cfgDnsProxyScript
                      onTextChanged: root.cfgDnsProxyScript = text
                    }

                    Flow {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      ActionChip {
                        label: strings.t("action.apply")
                        onClicked: root.applyModuleVars({
                          "dns.proxy.port": root.cfgDnsProxyPort,
                          "dns.proxy.address": root.cfgDnsProxyAddr,
                          "dns.proxy.script": root.cfgDnsProxyScript
                        })
                      }

                      ActionChip {
                        label: strings.t("action.applyStart")
                        active: true
                        onClicked: root.startModuleWithVars("dns.proxy", {
                          "dns.proxy.port": root.cfgDnsProxyPort,
                          "dns.proxy.address": root.cfgDnsProxyAddr,
                          "dns.proxy.script": root.cfgDnsProxyScript
                        }, false)
                      }
                    }
                  }

                  ModuleCard {
                    modName: "dns.spoof"
                    running: Boolean(root.modules["dns.spoof"])
                    danger: true
                    summary: root.envStr("dns.spoof.domains", "")
                    onToggleClicked: {
                      if (running) {
                        root.stopModule("dns.spoof")
                      } else {
                        root.startModuleWithVars("dns.spoof", {
                          "dns.spoof.domains": root.cfgDnsSpoofDomains,
                          "dns.spoof.address": root.cfgDnsSpoofAddr,
                          "dns.spoof.all": root.cfgDnsSpoofAll ? "true" : "false"
                        }, false)
                      }
                    }

                    Rectangle { width: parent.width - parent.leftPadding - parent.rightPadding; height: 1; color: Util.alpha(Commons.Color.popups.text, 0.08) }

                    TextField {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      placeholderText: "dns.spoof.domains (cth. example.com)"
                      text: root.cfgDnsSpoofDomains
                      onTextChanged: root.cfgDnsSpoofDomains = text
                    }

                    TextField {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      placeholderText: "dns.spoof.address (IP tujuan, opsional)"
                      text: root.cfgDnsSpoofAddr
                      onTextChanged: root.cfgDnsSpoofAddr = text
                    }

                    Flow {
                      width: parent.width - parent.leftPadding - parent.rightPadding
                      spacing: Style.space(6)

                      ActionChip {
                        label: "all: " + (root.cfgDnsSpoofAll ? "true" : "false")
                        active: root.cfgDnsSpoofAll
                        onClicked: root.cfgDnsSpoofAll = !root.cfgDnsSpoofAll
                      }

                      ActionChip {
                        label: strings.t("action.apply")
                        onClicked: root.applyModuleVars({
                          "dns.spoof.domains": root.cfgDnsSpoofDomains,
                          "dns.spoof.address": root.cfgDnsSpoofAddr,
                          "dns.spoof.all": root.cfgDnsSpoofAll ? "true" : "false"
                        })
                      }

                      ActionChip {
                        label: strings.t("action.applyStart")
                        active: true
                        onClicked: root.startModuleWithVars("dns.spoof", {
                          "dns.spoof.domains": root.cfgDnsSpoofDomains,
                          "dns.spoof.address": root.cfgDnsSpoofAddr,
                          "dns.spoof.all": root.cfgDnsSpoofAll ? "true" : "false"
                        }, false)
                      }
                    }
                  }
                }

                // Other & Utils
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  PlainText {
                    text: strings.t("section.other")
                    opacity: 0.7
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Flow {
                    width: parent.width
                    spacing: Style.space(6)

                    ActionChip {
                      label: "caplets.update"
                      onClicked: root.runCommand("caplets.update")
                    }
                    ActionChip {
                      label: "events.clear"
                      onClicked: root.clearLogs()
                    }
                    ActionChip {
                      label: "wifi.recon off"
                      visible: Boolean(root.modules["wifi.recon"])
                      danger: true
                      onClicked: root.stopModule("wifi.recon")
                    }
                    ActionChip {
                      label: "ble.recon off"
                      visible: Boolean(root.modules["ble.recon"])
                      danger: true
                      onClicked: root.stopModule("ble.recon")
                    }
                  }
                }
              }
            }

            EdgeFade {
              topEdge: true
              shown: modulesFlick.interactive && modulesFlick.contentY > 2
            }

            EdgeFade {
              topEdge: false
              shown: modulesFlick.interactive && modulesFlick.contentY < Math.max(0, modulesFlick.contentHeight - modulesFlick.height - 2)
            }
          }

          Rectangle {
            width: parent.width
            height: 1
            color: Util.alpha(Commons.Color.popups.text, 0.1)
          }

          // Pinned command runner
          Column {
            width: parent.width
            spacing: Style.space(5)

            PlainText {
              text: strings.t("section.command")
              opacity: 0.7
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            RowLayout {
              width: parent.width
              spacing: Style.space(6)

              TextField {
                id: cmdInput
                Layout.fillWidth: true
                placeholderText: strings.t("placeholder.command")
                onAccepted: {
                  root.runCommand(cmdInput.text)
                  cmdInput.text = ""
                }
              }

              ActionChip {
                label: strings.t("action.run")
                onClicked: {
                  root.runCommand(cmdInput.text)
                  cmdInput.text = ""
                }
              }
            }
          }
        }
      }
    }
  }
}
