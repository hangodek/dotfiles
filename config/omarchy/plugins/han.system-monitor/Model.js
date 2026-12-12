.pragma library

function finiteNumber(value, fallback) {
  var number = Number(value)
  return isFinite(number) ? number : fallback
}

function clamp(value, minimum, maximum) {
  return Math.max(minimum, Math.min(maximum, value))
}

// Shared bar tooltip and notifications may render strings with Text.AutoText.
// Neutralize markup characters and control sequences before passing dynamic values.
function neutralizeMarkup(value) {
  return String(value === undefined || value === null ? "" : value)
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")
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

function parseCpu(raw, previous, includeCores) {
  var withCores = includeCores !== false
  var lines = String(raw || "").split("\n")
  var snapshots = ({})
  var usages = ({})

  for (var i = 0; i < lines.length; i++) {
    var trimmed = lines[i].trim()
    if (!trimmed) continue
    var fields = trimmed.split(/\s+/)
    var key = fields[0] || ""
    if (!withCores && key !== "cpu") {
      if (key.indexOf("cpu") === 0) break
      continue
    }
    if (!/^cpu\d*$/.test(key)) continue

    var values = []
    for (var field = 1; field <= 8; field++) values.push(finiteNumber(fields[field], 0))
    var total = 0
    for (var value = 0; value < values.length; value++) total += values[value]
    var idle = values[3] + values[4]
    snapshots[key] = { total: total, idle: idle }

    var before = previous ? previous[key] : null
    if (!before) continue
    var totalDelta = total - before.total
    var idleDelta = idle - before.idle
    if (totalDelta <= 0 || idleDelta < 0) continue
    usages[key] = clamp((totalDelta - idleDelta) * 100 / totalDelta, 0, 100)
  }

  var cores = []
  if (withCores) {
    var labels = Object.keys(usages).filter(function(label) { return label !== "cpu" })
    labels.sort(function(a, b) { return Number(a.slice(3)) - Number(b.slice(3)) })
    for (var core = 0; core < labels.length; core++) {
      cores.push({ name: labels[core].toUpperCase(), percent: usages[labels[core]] })
    }
  }

  return {
    snapshot: snapshots,
    overall: usages.cpu === undefined ? -1 : usages.cpu,
    cores: cores
  }
}

function parseMemory(raw) {
  var values = ({})
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var match = lines[i].match(/^([A-Za-z_()]+):\s+(\d+)/)
    if (match) values[match[1]] = Number(match[2]) * 1024
  }

  var total = values.MemTotal || 0
  var available = values.MemAvailable !== undefined ? values.MemAvailable : (values.MemFree || 0)
  var used = total > 0 ? Math.max(0, total - available) : 0
  var swapTotal = values.SwapTotal || 0
  var swapUsed = Math.max(0, swapTotal - (values.SwapFree || 0))
  return {
    total: total,
    used: used,
    percent: total > 0 ? clamp(used * 100 / total, 0, 100) : -1,
    swapTotal: swapTotal,
    swapUsed: swapUsed,
    swapPercent: swapTotal > 0 ? clamp(swapUsed * 100 / swapTotal, 0, 100) : -1
  }
}

function parseZramMmStat(raw, disksizeRaw) {
  var fields = String(raw || "").trim().split(/\s+/)
  if (fields.length < 3) return null
  var orig = finiteNumber(fields[0], -1)
  var compr = finiteNumber(fields[1], -1)
  var memUsed = finiteNumber(fields[2], -1)
  if (orig < 0 || compr < 0 || memUsed < 0) return null
  var disksize = finiteNumber(String(disksizeRaw || "").trim(), 0)
  var ratio = compr > 0 ? (orig / compr) : 0
  return {
    origBytes: orig,
    comprBytes: compr,
    memUsedBytes: memUsed,
    disksizeBytes: disksize,
    ratio: ratio
  }
}

function parseLoad(raw) {
  var fields = String(raw || "").trim().split(/\s+/)
  return {
    one: finiteNumber(fields[0], -1),
    five: finiteNumber(fields[1], -1),
    fifteen: finiteNumber(fields[2], -1)
  }
}

function parseUptime(raw) {
  return Math.max(0, finiteNumber(String(raw || "").trim().split(/\s+/)[0], 0))
}

function parseDefaultInterface(raw) {
  var lines = String(raw || "").split("\n")
  for (var i = 1; i < lines.length; i++) {
    var fields = lines[i].trim().split(/\s+/)
    if (fields.length < 4 || fields[1] !== "00000000") continue
    var flags = parseInt(fields[3], 16)
    if (isFinite(flags) && (flags & 2) !== 0) return sanitizeLabel(fields[0], 32)
  }
  return ""
}

function parseNetwork(raw, interfaceName) {
  if (!interfaceName) return null
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var separator = lines[i].indexOf(":")
    if (separator < 0) continue
    var name = lines[i].slice(0, separator).trim()
    if (name !== interfaceName) continue
    var fields = lines[i].slice(separator + 1).trim().split(/\s+/)
    if (fields.length < 9) return null
    return { rx: finiteNumber(fields[0], 0), tx: finiteNumber(fields[8], 0) }
  }
  return null
}

function parseDisk(raw, devices) {
  var wanted = ({})
  for (var i = 0; i < devices.length; i++) wanted[String(devices[i])] = true
  var readSectors = 0
  var writeSectors = 0
  var found = false
  var lines = String(raw || "").split("\n")

  for (var line = 0; line < lines.length; line++) {
    var fields = lines[line].trim().split(/\s+/)
    if (fields.length < 10 || !wanted[fields[2]]) continue
    readSectors += finiteNumber(fields[5], 0)
    writeSectors += finiteNumber(fields[9], 0)
    found = true
  }

  return found ? { readBytes: readSectors * 512, writeBytes: writeSectors * 512 } : null
}

function parseDiscovery(raw) {
  var result = {
    cpuTempPath: "",
    gpuDriver: "",
    gpuBusyPath: "",
    gpuIdleMsPath: "",
    gpuFreqActPath: "",
    gpuFreqMaxPath: "",
    gpuTempPath: "",
    gpuVramUsedPath: "",
    gpuVramTotalPath: "",
    zramMmStatPath: "",
    zramDisksizePath: "",
    zramAlgoPath: "",
    cpufreqCurPaths: [],
    cpufreqMaxPath: "",
    cpufreqGovPath: "",
    cpufreqEppPath: "",
    batStatusPath: "",
    batCapacityPath: "",
    batPowerPath: "",
    batVoltagePath: "",
    batCurrentPath: "",
    acOnlinePath: "",
    devices: [],
    platformSensors: [],
    fans: []
  }
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var separator = lines[i].indexOf("\t")
    if (separator < 0) continue
    var key = lines[i].slice(0, separator)
    var value = lines[i].slice(separator + 1).trim()
    if (key === "cpu_temp") result.cpuTempPath = value
    else if (key === "gpu_driver") result.gpuDriver = sanitizeLabel(value, 24)
    else if (key === "gpu_busy") result.gpuBusyPath = value
    else if (key === "gpu_idle_ms") result.gpuIdleMsPath = value
    else if (key === "gpu_freq_act") result.gpuFreqActPath = value
    else if (key === "gpu_freq_max") result.gpuFreqMaxPath = value
    else if (key === "gpu_temp") result.gpuTempPath = value
    else if (key === "gpu_vram_used") result.gpuVramUsedPath = value
    else if (key === "gpu_vram_total") result.gpuVramTotalPath = value
    else if (key === "zram_mm_stat") result.zramMmStatPath = value
    else if (key === "zram_disksize") result.zramDisksizePath = value
    else if (key === "zram_algo") result.zramAlgoPath = value
    else if (key === "cpufreq_cur" && value !== "") result.cpufreqCurPaths.push(value)
    else if (key === "cpufreq_max") result.cpufreqMaxPath = value
    else if (key === "cpufreq_gov") result.cpufreqGovPath = value
    else if (key === "cpufreq_epp") result.cpufreqEppPath = value
    else if (key === "bat_status") result.batStatusPath = value
    else if (key === "bat_capacity") result.batCapacityPath = value
    else if (key === "bat_power") result.batPowerPath = value
    else if (key === "bat_voltage") result.batVoltagePath = value
    else if (key === "bat_current") result.batCurrentPath = value
    else if (key === "ac_online") result.acOnlinePath = value
    else if (key === "disk" && value !== "") result.devices.push(sanitizeLabel(value, 32))
    else if (key === "platform_sensor" && value !== "") {
      var fields = value.split("\t")
      if (fields.length >= 3 && (fields[1] === "temp" || fields[1] === "power")) {
        result.platformSensors.push({
          path: fields[0],
          kind: fields[1],
          label: sanitizeLabel(fields.slice(2).join(" "), 40)
        })
      }
    } else if (key === "fan" && value !== "") {
      var parts = value.split("\t")
      var fanIndex = Number(parts[1])
      if (parts.length >= 3 && isFinite(fanIndex) && fanIndex > 0) {
        result.fans.push({
          path: parts[0],
          index: fanIndex,
          label: sanitizeLabel(parts.slice(2).join(" ") || ("Fan " + fanIndex), 32)
        })
      }
    }
  }
  return result
}

function parseGpuPercent(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  if (text === "") return -1
  var value = Number(text)
  return isFinite(value) && value >= 0 ? clamp(value, 0, 100) : -1
}

// Intel xe/i915 publishes cumulative GT RC6 idle residency in milliseconds.
// Busy percentage over an elapsed interval is 100 * (1 - deltaIdle / elapsed).
function computeIdleResidencyBusy(raw, prevSnapshot, nowMs) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  if (text === "" || !/^\d+(\.\d+)?$/.test(text)) {
    return { snapshot: prevSnapshot, busyPercent: -1 }
  }
  var idleMs = Number(text)
  var nextSnapshot = { idleMs: idleMs, time: nowMs }
  if (!prevSnapshot || !isFinite(prevSnapshot.idleMs) || !isFinite(prevSnapshot.time)) {
    return { snapshot: nextSnapshot, busyPercent: -1 }
  }
  var elapsed = nowMs - prevSnapshot.time
  var deltaIdle = idleMs - prevSnapshot.idleMs
  if (elapsed <= 50 || elapsed > 65000 || deltaIdle < 0) {
    return { snapshot: nextSnapshot, busyPercent: -1 }
  }
  var activeRatio = 1 - (deltaIdle / elapsed)
  return {
    snapshot: nextSnapshot,
    busyPercent: clamp(activeRatio * 100, 0, 100)
  }
}

function parseByteCount(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  if (text === "") return -1
  var value = Number(text)
  return isFinite(value) && value >= 0 ? value : -1
}

function parseMhzValue(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  if (text === "") return -1
  var value = Number(text)
  return isFinite(value) && value >= 0 ? value : -1
}

function parseSensorValue(raw, kind) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  if (text === "") return -1
  var value = Number(text)
  if (!isFinite(value) || value < 0) return -1
  return kind === "power" ? value / 1000000 : value / 1000
}

function parseBatteryWatts(powerRaw, voltageRaw, currentRaw) {
  var pText = String(powerRaw === undefined || powerRaw === null ? "" : powerRaw).trim()
  if (pText !== "") {
    var p = Number(pText)
    if (isFinite(p) && p >= 0) return p / 1000000
  }
  var v = Number(String(voltageRaw === undefined || voltageRaw === null ? "" : voltageRaw).trim())
  var c = Number(String(currentRaw === undefined || currentRaw === null ? "" : currentRaw).trim())
  if (isFinite(v) && isFinite(c) && v > 0 && c >= 0) {
    return (v / 1000000) * (c / 1000000)
  }
  return -1
}

var CAPACITY_FILESYSTEMS = {
  ext2: true, ext3: true, ext4: true, btrfs: true, xfs: true, f2fs: true,
  zfs: true, jfs: true, reiserfs: true, nilfs2: true, bcachefs: true,
  vfat: true, exfat: true, ntfs: true, ntfs3: true, hfsplus: true, ufs: true
}

function parseFilesystems(raw) {
  var lines = String(raw || "").trim().split("\n")
  var byDevice = ({})
  var order = []

  for (var i = 1; i < lines.length; i++) {
    var fields = lines[i].trim().split(/\s+/)
    if (fields.length < 7) continue
    var device = fields[0]
    var type = fields[1]
    var mount = fields.slice(6).join(" ")
    if (mount !== "/" && !CAPACITY_FILESYSTEMS[type]) continue

    var total = finiteNumber(fields[2], 0) * 1024
    var used = finiteNumber(fields[3], 0) * 1024
    var entry = {
      mount: sanitizeLabel(mount, 128),
      fsType: sanitizeLabel(type, 16),
      total: total,
      used: used,
      percent: total > 0 ? clamp(used * 100 / total, 0, 100) : -1
    }

    var seen = byDevice[device]
    if (!seen) {
      byDevice[device] = entry
      order.push(device)
    } else if (mount.length < seen.mount.length) {
      byDevice[device] = entry
    }
  }

  var result = []
  for (var d = 0; d < order.length; d++) result.push(byDevice[order[d]])
  return result
}

function parseTopProcesses(raw) {
  var lines = String(raw || "").split("\n")
  var rows = []
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line === "") continue
    var fields = line.split("\t")
    if (fields.length < 5) continue
    var pid = parseInt(fields[0], 10)
    var cpu = finiteNumber(fields[1], 0)
    var mem = finiteNumber(fields[2], 0)
    var rssKib = finiteNumber(fields[3], 0)
    var comm = sanitizeLabel(fields.slice(4).join(" "), 28)
    if (!isFinite(pid) || pid <= 1 || comm === "") continue
    rows.push({
      pid: pid,
      cpuPercent: clamp(cpu, 0, 1000),
      memPercent: clamp(mem, 0, 100),
      rssBytes: Math.max(0, rssKib * 1024),
      comm: comm
    })
    if (rows.length >= 6) break
  }
  return rows
}

function parsePowerProfiles(raw) {
  var lines = String(raw || "").split("\n")
  var list = []
  var active = ""
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line === "") continue
    var parts = line.split("\t")
    var name = sanitizeLabel(parts[0], 24)
    if (name === "") continue
    list.push(name)
    if (parts[1] === "1") active = name
  }
  return { profiles: list, active: active }
}

function isProtectedProcess(comm) {
  var name = String(comm || "").toLowerCase()
  return name === "systemd" || name === "init" || name === "hyprland" ||
    name === "omarchy-shell" || name === "quickshell" || name === "dbus-daemon" ||
    name === "pipewire" || name === "wireplumber"
}

function peakValue(history) {
  var peak = 0
  if (!history) return peak
  for (var i = 0; i < history.length; i++) {
    var value = Number(history[i].value)
    if (isFinite(value) && value > peak) peak = value
  }
  return peak
}

function maximumPercent(cores) {
  var peak = -1
  if (!cores) return peak
  for (var i = 0; i < cores.length; i++) {
    var value = Number(cores[i].percent)
    if (isFinite(value) && value > peak) peak = value
  }
  return peak
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    finiteNumber: finiteNumber,
    clamp: clamp,
    neutralizeMarkup: neutralizeMarkup,
    sanitizeLabel: sanitizeLabel,
    parseCpu: parseCpu,
    parseMemory: parseMemory,
    parseZramMmStat: parseZramMmStat,
    parseLoad: parseLoad,
    parseUptime: parseUptime,
    parseDefaultInterface: parseDefaultInterface,
    parseNetwork: parseNetwork,
    parseDisk: parseDisk,
    parseDiscovery: parseDiscovery,
    parseGpuPercent: parseGpuPercent,
    computeIdleResidencyBusy: computeIdleResidencyBusy,
    parseByteCount: parseByteCount,
    parseMhzValue: parseMhzValue,
    parseSensorValue: parseSensorValue,
    parseBatteryWatts: parseBatteryWatts,
    parseFilesystems: parseFilesystems,
    parseTopProcesses: parseTopProcesses,
    parsePowerProfiles: parsePowerProfiles,
    isProtectedProcess: isProtectedProcess,
    peakValue: peakValue,
    maximumPercent: maximumPercent
  }
}
