.pragma library
.import "DeviceDb.js" as DeviceDb

var MAX_HOSTS = 100
var MAX_EVENTS = 80
var MAX_STR = 96

function isRandomizedMac(mac) {
  var s = String(mac || "").trim()
  var m = s.match(/^([0-9a-fA-F]{2}):/)
  if (!m) return false
  var first = parseInt(m[1], 16)
  return !isNaN(first) && (first & 0x02) !== 0
}

function macOuiPrefix(mac) {
  var s = String(mac || "").toUpperCase().replace(/[^0-9A-F]/g, "")
  return s.length >= 6 ? s.slice(0, 6) : ""
}

function lookupAppleModel(rawModel) {
  var s = cleanText(rawModel, 48)
  if (s === "") return ""
  var key = s.toUpperCase()
  if (DeviceDb.APPLE_MODELS && DeviceDb.APPLE_MODELS[key]) {
    return DeviceDb.APPLE_MODELS[key]
  }
  return ""
}

function shortVendorName(vendor) {
  var v = cleanText(vendor, 96)
  if (v === "") return ""
  var u = v.toUpperCase()
  var aliases = DeviceDb.VENDOR_ALIASES || []
  for (var i = 0; i < aliases.length; i++) {
    if (u.indexOf(aliases[i][0]) !== -1) {
      return aliases[i][1]
    }
  }
  return v.replace(/\s*(CO\.?,?\s*LTD\.?|CORP\.?,?\s*LTD\.?|CORPORATION|INC\.?|LLC|LTD\.?|GMBH|S\.?A\.?|B\.?V\.?|TECHNOLOGIES|TECHNOLOGY|COMMUNICATIONS|ELECTRONICS).*$/i, "").trim()
}

function extractHostMetadata(h) {
  var metaVals = (h && h.meta && h.meta.values && typeof h.meta.values === "object")
    ? h.meta.values
    : {}
  var host = cleanText(h.alias || h.hostname || metaVals["mdns:hostname"] || metaVals["nbns:hostname"] || metaVals["dhcp:hostname"], 64)
    .replace(/\.+$/, "")
  var rawModel = cleanText(
    metaVals["mdns:model"] || metaVals["mdns:am"] || metaVals["upnp:modelName"] || metaVals["upnp:model"],
    48
  )
  var upnpName = cleanText(metaVals["upnp:friendlyName"], 48)
  if (host === "" && upnpName !== "") host = upnpName

  var decodedModel = lookupAppleModel(rawModel)
  var modelLabel = decodedModel !== "" ? decodedModel : rawModel

  // Collect concise list of discovered open ports if any (max 4).
  var portList = []
  if (metaVals.ports && typeof metaVals.ports === "object") {
    var pkeys = Object.keys(metaVals.ports)
    for (var i = 0; i < pkeys.length && i < 4; i++) {
      if (/^\d{1,5}$/.test(pkeys[i])) portList.push(pkeys[i])
    }
  }

  return {
    hostname: host,
    rawModel: rawModel,
    modelLabel: modelLabel,
    portsText: portList.join(", "),
    randomizedMac: isRandomizedMac(h.mac)
  }
}

function cleanText(value, maxLen) {
  if (value === undefined || value === null) return ""
  var limit = maxLen > 0 ? maxLen : MAX_STR
  var s = String(value)
    // Strip ANSI escape codes from Bettercap sys.log / net.sniff messages
    .replace(/\u001b\[[0-9;]*[a-zA-Z]/g, "")
    .replace(/[\u0000-\u001F\u007F]+/g, " ")
    .trim()
  if (s.length > limit) {
    s = s.slice(0, limit - 1) + "…"
  }
  return s
}

function normalizeUrl(raw, fallback) {
  var s = cleanText(raw, 200).replace(/\/+$/, "")
  if (s.indexOf("http://") === 0 || s.indexOf("https://") === 0) {
    return s
  }
  return fallback
}

function isSafeInterfaceName(name) {
  return /^[a-zA-Z0-9_.:-]{1,32}$/.test(name)
}

function isSafeIp(value) {
  var s = String(value || "").trim()
  if (s === "") return false
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(s)) {
    var parts = s.split(".")
    for (var i = 0; i < 4; i++) {
      var n = parseInt(parts[i], 10)
      if (isNaN(n) || n < 0 || n > 255) return false
    }
    return true
  }
  return /^[0-9a-fA-F:]{3,45}$/.test(s) && s.indexOf(":") !== -1
}

function isSafeMac(value) {
  var s = String(value || "").trim()
  return /^[0-9a-fA-F]{2}([:\-][0-9a-fA-F]{2}){5}$/.test(s)
}

function formatAliasCmd(mac, name) {
  var m = String(mac || "").trim()
  if (!isSafeMac(m)) return ""
  var n = String(name === undefined || name === null ? "" : name)
    .replace(/[\u0000-\u001F\u007F;"\\]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  if (n.length > 48) n = n.slice(0, 48).trim()
  if (n === "") return "alias " + m + ' ""'
  return "alias " + m + ' "' + n + '"'
}

function expandTargetTemplate(cmd, ip, mac) {
  var out = cleanText(cmd, 240)
  if (out === "") return ""
  var safeIp = isSafeIp(ip) ? String(ip).trim() : ""
  var safeMac = isSafeMac(mac) ? String(mac).trim() : ""
  if (safeIp !== "") {
    out = out.replace(/\$IP\b|\{ip\}/gi, safeIp)
  }
  if (safeMac !== "") {
    out = out.replace(/\$MAC\b|\{mac\}/gi, safeMac)
  }
  return out
}

function encodeBase64(input) {
  var chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  var str = String(input || "")
  var out = ""
  var i = 0
  while (i < str.length) {
    var c1 = str.charCodeAt(i++) & 0xFF
    if (i === str.length) {
      out += chars.charAt(c1 >> 2)
      out += chars.charAt((c1 & 0x3) << 4)
      out += "=="
      break
    }
    var c2 = str.charCodeAt(i++) & 0xFF
    if (i === str.length) {
      out += chars.charAt(c1 >> 2)
      out += chars.charAt(((c1 & 0x3) << 4) | ((c2 & 0xF0) >> 4))
      out += chars.charAt((c2 & 0xF) << 2)
      out += "="
      break
    }
    var c3 = str.charCodeAt(i++) & 0xFF
    out += chars.charAt(c1 >> 2)
    out += chars.charAt(((c1 & 0x3) << 4) | ((c2 & 0xF0) >> 4))
    out += chars.charAt(((c2 & 0xF) << 2) | ((c3 & 0xC0) >> 6))
    out += chars.charAt(c3 & 0x3F)
  }
  return out
}

function formatSetCmd(key, value) {
  var k = String(key || "").trim()
  if (!/^[a-zA-Z0-9_.]{1,64}$/.test(k)) return ""
  var v = String(value === undefined || value === null ? "" : value)
    .replace(/[\u0000-\u001F\u007F;]/g, " ")
    .trim()
  if (v.length > 180) v = v.slice(0, 180)
  if (v === "") return "set " + k + ' ""'
  if (/^[a-zA-Z0-9_.,:/@\-+=]+$/.test(v)) {
    return "set " + k + " " + v
  }
  return "set " + k + ' "' + v.replace(/\\/g, "\\\\").replace(/"/g, '\\"') + '"'
}

function parseSniffHostIp(filterExpr) {
  var s = String(filterExpr || "").trim()
  var m = s.match(/^host\s+([0-9a-fA-F.:]+)$/i)
  return m && isSafeIp(m[1]) ? m[1] : ""
}

function parseLastSeenAgeSec(iso, nowIso) {
  var t = Date.parse(String(iso || ""))
  var n = nowIso ? Date.parse(String(nowIso)) : Date.now()
  if (isNaN(t) || isNaN(n)) return 0
  return Math.max(0, Math.floor((n - t) / 1000))
}

function formatStaleAge(ageSec) {
  var s = Number(ageSec) || 0
  if (s < 60) return ""
  var m = Math.floor(s / 60)
  if (m < 60) return m + "m"
  var h = Math.floor(m / 60)
  return h + "h"
}

function parseSession(payload) {
  var result = {
    hosts: [],
    modules: {},
    env: {},
    ifaceName: "",
    ifaceIp: "",
    gatewayIp: "",
    gatewayMac: "",
    gatewayVendor: "",
    version: ""
  }

  if (!payload || typeof payload !== "object") {
    return result
  }

  result.version = cleanText(payload.version, 32)
  if (payload.interface && typeof payload.interface === "object") {
    result.ifaceName = cleanText(payload.interface.name, 32)
    result.ifaceIp = cleanText(payload.interface.ipv4, 48)
  }
  if (payload.gateway && typeof payload.gateway === "object") {
    result.gatewayIp = cleanText(payload.gateway.ipv4, 48)
    result.gatewayMac = cleanText(payload.gateway.mac, 32)
    result.gatewayVendor = shortVendorName(payload.gateway.vendor)
  }

  // Bettercap exposes env either as payload.env.data or directly as payload.env
  var rawEnv = payload.env && typeof payload.env === "object"
    ? (payload.env.data && typeof payload.env.data === "object" ? payload.env.data : payload.env)
    : null
  if (rawEnv) {
    var envKeys = Object.keys(rawEnv)
    for (var ek = 0; ek < envKeys.length && ek < 256; ek++) {
      var key = envKeys[ek]
      if (!/^[a-zA-Z0-9_.]{1,64}$/.test(key)) continue
      var val = rawEnv[key]
      if (val === undefined || val === null || typeof val === "object") continue
      result.env[key] = cleanText(String(val), 180)
    }
  }

  if (Array.isArray(payload.modules)) {
    for (var i = 0; i < payload.modules.length && i < 128; i++) {
      var m = payload.modules[i]
      if (m && typeof m.name === "string") {
        var name = cleanText(m.name, 48)
        result.modules[name] = Boolean(m.running)
      }
    }
  }

  var rawHosts = payload.lan && Array.isArray(payload.lan.hosts) ? payload.lan.hosts : []
  var count = Math.min(rawHosts.length, MAX_HOSTS)
  for (var j = 0; j < count; j++) {
    var h = rawHosts[j]
    if (!h || typeof h !== "object") continue
    var ip = cleanText(h.ipv4 || h.ipv6, 48)
    var mac = cleanText(h.mac, 32)
    var vendor = cleanText(h.vendor, 80)
    var meta = extractHostMetadata(h)
    if (ip === "" && mac === "") continue
    var ageSec = parseLastSeenAgeSec(h.last_seen, payload.polled_at)
    result.hosts.push({
      ip: ip,
      mac: mac,
      alias: cleanText(h.alias, 48),
      hostname: meta.hostname,
      vendor: vendor,
      vendorShort: shortVendorName(vendor),
      modelLabel: meta.modelLabel,
      rawModel: meta.rawModel,
      portsText: meta.portsText,
      randomizedMac: meta.randomizedMac,
      ageSec: ageSec,
      isStale: ageSec >= 90,
      staleLabel: formatStaleAge(ageSec),
      sortKey: ipToSortKey(ip)
    })
  }

  result.hosts.sort(function(a, b) {
    var aStale = a.isStale ? 1 : 0
    var bStale = b.isStale ? 1 : 0
    if (aStale !== bStale) return aStale - bStale
    if (a.sortKey !== b.sortKey) return a.sortKey - b.sortKey
    return a.mac.localeCompare(b.mac)
  })

  return result
}

function formatEventTime(iso) {
  var s = cleanText(iso, 40)
  var match = s.match(/T(\d{2}:\d{2}:\d{2})/)
  if (match && match[1]) return match[1]
  match = s.match(/(\d{2}:\d{2}:\d{2})/)
  return match && match[1] ? match[1] : "--:--:--"
}

function shortTag(tag) {
  var t = cleanText(tag, 48)
  if (t.indexOf("net.sniff.") === 0) return t.slice(10)
  if (t === "endpoint.new") return "host+"
  if (t === "endpoint.lost") return "host-"
  if (t === "sys.log") return "sys"
  return t
}

function tagCategory(tag) {
  var t = String(tag || "").toLowerCase()
  if (t.indexOf("net.sniff.dns") === 0 || t.indexOf("dns.") === 0) return "dns"
  if (t.indexOf("net.sniff.http") === 0 || t.indexOf("http.") === 0 || t.indexOf("https.") === 0) return "http"
  if (t.indexOf("net.sniff") === 0) return "sniff"
  if (t.indexOf("endpoint.") === 0) return "endpoint"
  if (t.indexOf("arp.") === 0) return "arp"
  return "sys"
}

function summarizeEventData(tag, data) {
  if (data === undefined || data === null) return ""
  if (typeof data === "string") return cleanText(data, 180)
  if (typeof data !== "object") return cleanText(String(data), 180)

  if (data.message) return cleanText(data.message, 180)
  if (data.Message) return cleanText(data.Message, 180)

  var t = String(tag || "")
  if (t === "endpoint.new" || t === "endpoint.lost") {
    var ip = cleanText(data.ipv4 || data.ipv6, 48)
    var name = cleanText(data.alias || data.hostname, 48)
    var vendor = cleanText(data.vendor, 40)
    var mac = cleanText(data.mac, 32)
    var parts = []
    if (ip !== "") parts.push(ip)
    if (name !== "") parts.push(name)
    if (vendor !== "") parts.push("(" + vendor + ")")
    else if (mac !== "") parts.push(mac)
    return parts.join(" ")
  }

  if (data.protocol || data.from || data.to) {
    var p = cleanText(data.protocol, 16)
    var from = cleanText(data.from, 48)
    var to = cleanText(data.to, 48)
    var info = cleanText(data.info || data.data || data.domain || data.url, 120)
    var line = []
    if (p !== "") line.push(p)
    if (from !== "" && to !== "") line.push(from + " → " + to)
    else if (from !== "") line.push(from)
    if (info !== "") line.push(info)
    return line.join("  ")
  }

  // Fallback: compact key=value summary instead of raw JSON braces
  var keys = Object.keys(data)
  var kvs = []
  for (var i = 0; i < keys.length && i < 4; i++) {
    var k = keys[i]
    var v = data[k]
    if (v === undefined || v === null || typeof v === "object") continue
    kvs.push(k + "=" + cleanText(v, 48))
  }
  return kvs.length > 0 ? kvs.join(" ") : cleanText(t, 64)
}

function parseEvents(payload) {
  var out = []
  if (!Array.isArray(payload)) return out

  var limit = Math.min(payload.length, MAX_EVENTS)
  // Bettercap returns oldest first or newest first depending on version;
  // iterate and preserve newest-first ordering by sorting via raw time string.
  for (var i = 0; i < limit; i++) {
    var e = payload[payload.length - 1 - i]
    if (!e || typeof e !== "object") continue
    var tag = cleanText(e.tag, 48)
    var msg = summarizeEventData(tag, e.data)
    if (tag === "" && msg === "") continue
    var rawTime = cleanText(e.time, 40)
    out.push({
      key: rawTime + "|" + tag + "|" + msg,
      time: formatEventTime(e.time),
      tag: tag,
      shortTag: shortTag(tag),
      category: tagCategory(tag),
      message: msg,
      rawTime: rawTime
    })
  }
  return out
}

function filterEvents(events, category, query) {
  if (!Array.isArray(events)) return []
  var cat = String(category || "all")
  var q = cleanText(query, 64).toLowerCase()
  var out = []
  for (var i = 0; i < events.length; i++) {
    var ev = events[i]
    if (cat !== "all") {
      if (cat === "sniff") {
        if (ev.tag.indexOf("net.sniff") !== 0) continue
      } else if (ev.category !== cat) {
        continue
      }
    }
    if (q !== "") {
      var hay = (ev.tag + " " + ev.message + " " + ev.time).toLowerCase()
      if (hay.indexOf(q) === -1) continue
    }
    out.push(ev)
  }
  return out
}

function ipToSortKey(ip) {
  var parts = String(ip).split(".")
  if (parts.length !== 4) return 0xFFFFFFFF
  var total = 0
  for (var i = 0; i < 4; i++) {
    var n = parseInt(parts[i], 10)
    if (isNaN(n) || n < 0 || n > 255) return 0xFFFFFFFF
    total = total * 256 + n
  }
  return total
}

function filterHosts(hosts, query) {
  if (!Array.isArray(hosts)) return []
  var q = cleanText(query, 64).toLowerCase()
  if (q === "") return hosts
  var out = []
  for (var i = 0; i < hosts.length; i++) {
    var h = hosts[i]
    var hay = (
      h.ip + " " +
      (h.alias || "") + " " +
      (h.hostname || "") + " " +
      (h.mac || "") + " " +
      (h.vendor || "") + " " +
      (h.vendorShort || "") + " " +
      (h.modelLabel || "") + " " +
      (h.rawModel || "")
    ).toLowerCase()
    if (hay.indexOf(q) !== -1) out.push(h)
  }
  return out
}

function hostsSignature(hosts) {
  if (!Array.isArray(hosts) || hosts.length === 0) return ""
  var parts = []
  for (var i = 0; i < hosts.length; i++) {
    var h = hosts[i]
    parts.push(
      h.ip + "|" + h.mac + "|" + (h.alias || "") + "|" + (h.hostname || "") + "|" +
      (h.vendor || "") + "|" + (h.modelLabel || "") + "|" + (h.portsText || "") + "|" + (h.isStale ? "1" : "0")
    )
  }
  return parts.join("\n")
}

function eventsSignature(events) {
  if (!Array.isArray(events) || events.length === 0) return ""
  var parts = []
  for (var i = 0; i < events.length; i++) {
    parts.push(events[i].key || (events[i].rawTime + "|" + events[i].tag + "|" + events[i].message))
  }
  return parts.join("\n")
}

function countPrependedEvents(prevEvents, nextEvents) {
  if (!Array.isArray(nextEvents) || nextEvents.length === 0) return 0
  if (!Array.isArray(prevEvents) || prevEvents.length === 0) return nextEvents.length
  var prevHead = prevEvents[0].key
  var prevSecond = prevEvents.length > 1 ? prevEvents[1].key : null
  for (var i = 0; i < nextEvents.length; i++) {
    if (nextEvents[i].key === prevHead) {
      if (prevSecond === null || (i + 1 < nextEvents.length && nextEvents[i + 1].key === prevSecond)) {
        return i
      }
    }
  }
  return nextEvents.length
}

function extractEventHints(events) {
  var out = {}
  if (!Array.isArray(events)) return out

  function ensure(ip) {
    if (!out[ip]) {
      out[ip] = { name: "", model: "", vendor: "", os: "", services: [], sources: [] }
    }
    return out[ip]
  }

  function addHint(ip, model, name, vendor, osHint, svc, src) {
    if (!isSafeIp(ip)) return
    var e = ensure(ip)
    if (name && !e.name) e.name = cleanText(name, 48)
    if (model && (!e.model || model.length > e.model.length)) e.model = cleanText(model, 48)
    if (vendor && !e.vendor) e.vendor = cleanText(vendor, 32)
    if (osHint && !e.os) e.os = cleanText(osHint, 28)
    if (svc && e.services.indexOf(svc) === -1 && e.services.length < 5) e.services.push(svc)
    if (src && e.sources.indexOf(src) === -1 && e.sources.length < 5) e.sources.push(src)
  }

  for (var i = 0; i < events.length; i++) {
    var ev = events[i]
    if (!ev || !ev.message) continue
    var msg = String(ev.message)
    var tag = String(ev.tag || "").toLowerCase()

    // Try extracting a LAN IPv4 from the event summary message
    var ipMatch = msg.match(/\b((?:10|172\.(?:1[6-9]|2\d|3[01])|192\.168)\.\d{1,3}\.\d{1,3})\b/)
    if (!ipMatch) continue
    var ip = ipMatch[1]

    // 1. HTTP User-Agent hints (exact Android model or iOS/Windows/macOS version)
    var uaAndroid = msg.match(/Android\s+(\d+(?:\.\d+)?)\s*;\s*([^;)\]]{2,36})/i)
    if (uaAndroid) {
      var cand = cleanText(uaAndroid[2].replace(/\s*Build\/.*$/i, "").trim(), 36)
      var ver = "Android " + uaAndroid[1]
      var isGeneric = /^(linux|u|k|mobile|wv|en[-_][a-z]{2}|id[-_][a-z]{2})$/i.test(cand)
      addHint(ip, isGeneric ? "" : cand, "", "", ver, "", "ua")
      continue
    }
    var uaIos = msg.match(/(iPhone|iPad)(?:;[^)]*?OS\s+([0-9_]+))?/i)
    if (uaIos && tag.indexOf("http") !== -1) {
      var iosVer = uaIos[2] ? ("iOS " + uaIos[2].replace(/_/g, ".")) : "iOS"
      addHint(ip, uaIos[1], "", "Apple", iosVer, "", "ua")
      continue
    }

    // 2. DHCP Option 60 / Option 12 leaks
    var dhcpAndroid = msg.match(/android-dhcp-(\d+(?:\.\d+)?)/i)
    if (dhcpAndroid) {
      addHint(ip, "", "", "", "Android " + dhcpAndroid[1], "DHCP", "dhcp")
    }

    // 3. Brand/OS-specific DNS query clues (only high-signal domains)
    if (tag.indexOf("dns") !== -1) {
      var low = msg.toLowerCase()
      if (low.indexOf("connectivitycheck.gstatic.com") !== -1 || low.indexOf("play.googleapis.com") !== -1) {
        addHint(ip, "", "", "", "Android", "", "dns")
      } else if (low.indexOf("captive.apple.com") !== -1 || low.indexOf("icloud.com") !== -1 || low.indexOf("mesu.apple.com") !== -1) {
        addHint(ip, "", "", "Apple", "iOS/macOS", "", "dns")
      } else if (low.indexOf("msftconnecttest.com") !== -1 || low.indexOf("windowsupdate.com") !== -1) {
        addHint(ip, "", "", "Microsoft", "Windows", "", "dns")
      } else if (low.indexOf("infinixmobility.com") !== -1) {
        addHint(ip, "", "", "Infinix", "Android", "", "dns")
      } else if (low.indexOf("tecno-mobile.com") !== -1) {
        addHint(ip, "", "", "Tecno", "Android", "", "dns")
      } else if (low.indexOf("transsion.com") !== -1 || low.indexOf("hios.com") !== -1 || low.indexOf("xos.com") !== -1) {
        addHint(ip, "", "", "Transsion", "Android", "", "dns")
      } else if (low.indexOf("xiaomi.com") !== -1 || low.indexOf("miui.com") !== -1 || low.indexOf("mi.com") !== -1) {
        addHint(ip, "", "", "Xiaomi", "Android", "", "dns")
      } else if (low.indexOf("samsungcloud.com") !== -1 || low.indexOf("samsungapps.com") !== -1) {
        addHint(ip, "", "", "Samsung", "Android", "", "dns")
      } else if (low.indexOf("oppomobile.com") !== -1 || low.indexOf("heytap.com") !== -1 || low.indexOf("coloros.com") !== -1) {
        addHint(ip, "", "", "OPPO/realme", "Android", "", "dns")
      } else if (low.indexOf("vivoglobal.com") !== -1) {
        addHint(ip, "", "", "vivo", "Android", "", "dns")
      } else if (low.indexOf("hik-connect.com") !== -1 || low.indexOf("ezvizlife.com") !== -1) {
        addHint(ip, "", "", "Hikvision/EZVIZ", "Camera", "", "dns")
      } else if (low.indexOf("tuyaus.com") !== -1 || low.indexOf("tuyaeu.com") !== -1 || low.indexOf("tuyacn.com") !== -1) {
        addHint(ip, "", "", "Tuya", "IoT", "", "dns")
      }
    }
  }
  return out
}

function neutralizeMarkup(value) {
  return cleanText(value, 160)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
}
