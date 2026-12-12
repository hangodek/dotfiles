function sanitizeText(value, maxLen) {
  var limit = typeof maxLen === "number" && maxLen > 0 ? maxLen : 160
  return String(value === undefined || value === null ? "" : value)
    .replace(/[\r\n\t]+/g, " ")
    .replace(/[\u0000-\u001F\u007F]/g, "")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, limit)
}

function neutralizeMarkup(value) {
  return String(value === undefined || value === null ? "" : value)
    .replace(/[\r\n\t]+/g, " ")
    .replace(/[\u0000-\u001F\u007F]/g, "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
}

function sanitizeHref(value) {
  var raw = sanitizeText(value, 160)
  if (!raw || raw.charAt(0) !== "/") return ""
  if (/^[a-zA-Z]+:/.test(raw)) return ""
  return raw
}

function sanitizeArtUrl(value) {
  var raw = sanitizeText(value, 400)
  if (!raw) return ""
  if (/\.svg(\?|$)/i.test(raw) || raw.indexOf("equaliser") !== -1) return ""
  if (/^https:\/\/[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}(\/[^\s"'<>]*)?$/.test(raw)) return raw
  if (/^file:\/\/\/tmp\/\.com\.google\.Chrome\.[^<>"{}|\\^`\s]+$/.test(raw)) return raw
  if (/^file:\/\/\/[^<>"{}|\\^`\s]+$/.test(raw) && raw.indexOf("..") === -1) return raw
  return ""
}

function formatTime(seconds) {
  var total = Math.max(0, Math.floor(Number(seconds) || 0))
  var mins = Math.floor(total / 60)
  var secs = total % 60
  var h = Math.floor(mins / 60)
  var remM = mins % 60
  function pad(n) { return n < 10 ? "0" + n : String(n) }
  if (h > 0) return String(h) + ":" + pad(remM) + ":" + pad(secs)
  return pad(remM) + ":" + pad(secs)
}

function parseClockTimeToSec(text) {
  var clean = sanitizeText(text, 16)
  var m = clean.match(/^(\d{1,2}):(\d{2})(?::(\d{2}))?$/)
  if (!m) return -1
  if (m[3] !== undefined) {
    return Number(m[1]) * 3600 + Number(m[2]) * 60 + Number(m[3])
  }
  return Number(m[1]) * 60 + Number(m[2])
}

function isChromeMprisPlayer(player) {
  if (!player) return false
  var dbus = String(player.dbusName || "").toLowerCase()
  var entry = String(player.desktopEntry || "").toLowerCase()
  var identity = String(player.identity || "").toLowerCase()
  return dbus.indexOf("chromium") !== -1
    || dbus.indexOf("chrome") !== -1
    || dbus.indexOf("spotify") !== -1
    || entry.indexOf("chrome") !== -1
    || entry.indexOf("spotify") !== -1
    || identity.indexOf("chrome") !== -1
    || identity.indexOf("chromium") !== -1
    || identity.indexOf("spotify") !== -1
}

function selectSpotifyPlayer(players, bridgeState) {
  var list = Array.isArray(players) ? players : []
  var bridgeTitle = sanitizeText(bridgeState && bridgeState.trackTitle, 120).toLowerCase()
  var chromeCandidates = []
  var directSpotify = null

  for (var i = 0; i < list.length; i++) {
    var p = list[i]
    if (!p) continue
    var dbus = String(p.dbusName || "").toLowerCase()
    if (dbus.indexOf("spotify") !== -1) {
      directSpotify = p
      break
    }
    if (isChromeMprisPlayer(p)) {
      chromeCandidates.push(p)
    }
  }

  if (directSpotify) return directSpotify
  if (chromeCandidates.length === 0) return null

  if (bridgeTitle) {
    for (var j = 0; j < chromeCandidates.length; j++) {
      var title = sanitizeText(chromeCandidates[j].trackTitle, 120).toLowerCase()
      if (title && (title === bridgeTitle || title.indexOf(bridgeTitle) !== -1 || bridgeTitle.indexOf(title) !== -1)) {
        return chromeCandidates[j]
      }
    }
  }

  for (var k = 0; k < chromeCandidates.length; k++) {
    if (chromeCandidates[k].isPlaying) return chromeCandidates[k]
  }
  for (var m = 0; m < chromeCandidates.length; m++) {
    if (chromeCandidates[m].trackTitle || chromeCandidates[m].trackArtist) return chromeCandidates[m]
  }
  return chromeCandidates[0]
}

function isChromePlaybackStream(node) {
  if (!node || !node.isStream || !node.audio) return false
  var isOut = node.isSink === true
    || String(node.type || "").indexOf("Stream/Output/Audio") !== -1
    || String(node.type || "").indexOf("AudioOutStream") !== -1
  if (!isOut) return false
  var props = node.properties ? node.properties : {}
  var label = (String(props["application.name"] || "")
    + " " + String(node.description || "")
    + " " + String(node.name || "")
    + " " + String(props["media.name"] || "")).toLowerCase()
  return label.indexOf("chrome") !== -1 || label.indexOf("chromium") !== -1 || label.indexOf("spotify") !== -1
}

function sanitizeUri(value) {
  var raw = sanitizeText(value, 160)
  return /^spotify:[a-zA-Z0-9:_.-]+$/.test(raw) ? raw : ""
}

function sanitizeTrack(raw, fallbackIndex) {
  if (!raw || typeof raw !== "object") return null
  var title = sanitizeText(raw.title, 110)
  if (!title) return null
  var ariaRow = typeof raw.ariaRowIndex === "number" && isFinite(raw.ariaRowIndex) && raw.ariaRowIndex > 0
    ? Math.floor(raw.ariaRowIndex)
    : -1
  return {
    index: typeof raw.index === "number" && isFinite(raw.index) ? Math.max(0, Math.floor(raw.index)) : (fallbackIndex || 0),
    ariaRowIndex: ariaRow,
    title: title,
    artist: sanitizeText(raw.artist, 100),
    duration: sanitizeText(raw.duration, 12),
    href: sanitizeHref(raw.href),
    uri: sanitizeUri(raw.uri),
    uid: sanitizeText(raw.uid, 80),
    art: sanitizeArtUrl(raw.art),
    isPlaying: raw.isPlaying === true
  }
}

function sanitizeTrackList(rawList, maxItems) {
  var list = Array.isArray(rawList) ? rawList : []
  var cap = typeof maxItems === "number" && maxItems > 0 ? maxItems : 50
  var out = []
  for (var i = 0; i < list.length && out.length < cap; i++) {
    var t = sanitizeTrack(list[i], i)
    if (t) out.push(t)
  }
  return out
}

function sanitizeLibraryItem(raw, fallbackIndex) {
  if (!raw || typeof raw !== "object") return null
  var title = sanitizeText(raw.title, 90)
  if (!title) return null
  var validKinds = { liked: true, playlist: true, album: true, artist: true, podcast: true }
  var kind = validKinds[raw.kind] ? raw.kind : "playlist"
  return {
    id: sanitizeText(raw.id || raw.href || title, 180),
    href: sanitizeHref(raw.href),
    rowIndex: typeof raw.rowIndex === "number" && isFinite(raw.rowIndex) ? Math.max(0, Math.floor(raw.rowIndex)) : (fallbackIndex || 0),
    title: title,
    subtitle: sanitizeText(raw.subtitle, 90),
    kind: kind,
    art: sanitizeArtUrl(raw.art)
  }
}

function sanitizeLibraryList(rawList, maxItems) {
  var list = Array.isArray(rawList) ? rawList : []
  var cap = typeof maxItems === "number" && maxItems > 0 ? maxItems : 45
  var out = []
  for (var i = 0; i < list.length && out.length < cap; i++) {
    var item = sanitizeLibraryItem(list[i], i)
    if (item) out.push(item)
  }
  return out
}

function sanitizeBridgeState(raw) {
  if (!raw || typeof raw !== "object") {
    return {
      connected: false,
      tabOpen: false,
      loggedIn: false,
      isPlaying: false,
      trackTitle: "",
      trackArtist: "",
      trackHref: "",
      trackArtUrl: "",
      positionText: "",
      durationText: "",
      liked: false,
      shuffle: false,
      repeat: "off",
      capabilities: {},
      library: null
    }
  }
  var rep = raw.repeat === "track" || raw.repeat === "context" ? raw.repeat : "off"
  var caps = raw.capabilities && typeof raw.capabilities === "object" ? raw.capabilities : {}
  return {
    connected: raw.connected === true,
    tabOpen: raw.tabOpen === true,
    loggedIn: raw.loggedIn === true,
    isPlaying: raw.isPlaying === true,
    trackTitle: sanitizeText(raw.trackTitle, 140),
    trackArtist: sanitizeText(raw.trackArtist, 140),
    trackHref: sanitizeHref(raw.trackHref),
    trackArtUrl: sanitizeArtUrl(raw.trackArtUrl),
    positionText: sanitizeText(raw.positionText, 16),
    durationText: sanitizeText(raw.durationText, 16),
    liked: raw.liked === true,
    shuffle: raw.shuffle === true,
    repeat: rep,
    capabilities: {
      playPause: caps.playPause === true,
      next: caps.next === true,
      previous: caps.previous === true,
      shuffle: caps.shuffle === true,
      repeat: caps.repeat === true,
      like: caps.like === true,
      seek: caps.seek === true,
      queue: caps.queue === true,
      searchInput: caps.searchInput === true
    },
    library: Array.isArray(raw.library) ? sanitizeLibraryList(raw.library, 45) : null
  }
}

if (typeof module !== "undefined") {
  module.exports = {
    sanitizeText: sanitizeText,
    neutralizeMarkup: neutralizeMarkup,
    sanitizeHref: sanitizeHref,
    sanitizeArtUrl: sanitizeArtUrl,
    formatTime: formatTime,
    parseClockTimeToSec: parseClockTimeToSec,
    isChromeMprisPlayer: isChromeMprisPlayer,
    selectSpotifyPlayer: selectSpotifyPlayer,
    isChromeStreamNode: isChromePlaybackStream,
    isChromePlaybackStream: isChromePlaybackStream,
    sanitizeTrack: sanitizeTrack,
    sanitizeTrackList: sanitizeTrackList,
    sanitizeLibraryItem: sanitizeLibraryItem,
    sanitizeLibraryList: sanitizeLibraryList,
    sanitizeBridgeState: sanitizeBridgeState
  }
}
