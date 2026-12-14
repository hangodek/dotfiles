import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "han.spotify"

  // Optional preview properties for `omarchy agent look plugin --set ...`.
  property string previewTitle: ""
  property string previewArtist: ""
  property bool previewPlaying: false

  readonly property bool isPreviewMode: previewTitle !== "" || previewArtist !== "" || previewPlaying

  // PanelCoordinator lifecycle contract expected by Bar.findPanelWidget / Bar.requestPopout.
  property bool panelOpened: false
  readonly property bool opened: panelOpened
  property bool popoutSwitchClosing: false

  property string activeTab: "library"
  property bool volumeOpen: false
  property bool windowExists: false
  property string windowWorkspace: ""
  property bool bridgeSocketPresent: false
  property bool chromeRunning: false
  property bool extensionLoaded: false
  property bool needsChromeRestart: false
  property bool needsExtensionSetup: false

  property var bridgeState: Model.sanitizeBridgeState(null)
  property var libraryItems: []
  property var currentContext: null // { href, title, tracks }
  property var contextCache: ({})
  property string searchQuery: ""
  property var searchResults: ({ query: "", tracks: [], collections: [] })
  property var queueTracks: []
  property bool libraryLoading: false
  property bool contextLoading: false
  property bool searchLoading: false
  property bool queueLoading: false
  property string rpcErrorBanner: ""

  property bool statusInitialized: false
  property int connectPollCount: 0
  property int libraryRetryCount: 0
  property bool libraryReady: false
  property string pendingStatusAction: ""
  property var pendingStatusArgs: []
  property bool seekDragging: false
  property real seekPreviewSec: 0
  property real livePosSec: 0
  property double lastManualSeekMs: 0
  property bool restartingChrome: false
  property var rpcQueue: []
  property string activeRpcMethod: ""
  property var activeRpcParams: ({})

  readonly property bool showTrackInBar: setting("showTrackInBar", true) !== false
  readonly property int maxBarWidth: Math.max(80, Math.min(300, Number(setting("maxBarWidth", 180)) || 180))
  readonly property string ctlPath: decodeURIComponent(String(Qt.resolvedUrl("spotify_ctl.py")).replace(/^file:\/\//, ""))
  readonly property string bridgeStatePath: {
    var base = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    return base + "/han.spotify/bridge-state.json"
  }

  readonly property var mprisPlayers: Mpris.players && Mpris.players.values ? Mpris.players.values : []
  readonly property var activePlayer: isPreviewMode ? null : Model.selectSpotifyPlayer(mprisPlayers, bridgeState)

  readonly property var allPwNodes: Pipewire.nodes && Pipewire.nodes.values ? Pipewire.nodes.values : []
  readonly property var chromeStreams: {
    var out = []
    for (var i = 0; i < allPwNodes.length; i++) {
      if (Model.isChromePlaybackStream(allPwNodes[i])) out.push(allPwNodes[i])
    }
    return out
  }
  readonly property var activeStream: chromeStreams.length > 0 ? chromeStreams[0] : null
  readonly property real streamVolume: activeStream && activeStream.audio ? Math.max(0, Math.min(1, Number(activeStream.audio.volume) || 0)) : 1.0
  readonly property bool streamMuted: !!(activeStream && activeStream.audio && activeStream.audio.muted === true)

  readonly property bool bridgeConnected: !isPreviewMode && statusInitialized && bridgeSocketPresent
  readonly property bool windowVisibleOnDesktop: windowExists && windowWorkspace.indexOf("special:") !== 0
  readonly property string displayTitle: {
    if (previewTitle !== "") return Model.sanitizeText(previewTitle, 140)
    if (activePlayer && activePlayer.trackTitle) return Model.sanitizeText(activePlayer.trackTitle, 140)
    return root.bridgeConnected ? (bridgeState.trackTitle || "") : ""
  }
  readonly property string displayArtist: {
    if (previewArtist !== "") return Model.sanitizeText(previewArtist, 140)
    if (activePlayer && activePlayer.trackArtist) return Model.sanitizeText(activePlayer.trackArtist, 140)
    return root.bridgeConnected ? (bridgeState.trackArtist || "") : ""
  }
  readonly property string displayAlbum: activePlayer && activePlayer.trackAlbum ? Model.sanitizeText(activePlayer.trackAlbum, 120) : ""
  readonly property string displayArtUrl: {
    if (root.bridgeConnected && bridgeState.trackArtUrl) return bridgeState.trackArtUrl
    if (activePlayer && activePlayer.trackArtUrl) return Model.sanitizeArtUrl(activePlayer.trackArtUrl)
    return ""
  }
  readonly property bool isPlaying: {
    if (previewPlaying) return true
    if (activePlayer) return !!activePlayer.isPlaying
    return root.bridgeConnected && bridgeState.isPlaying === true
  }
  readonly property bool hasTrack: displayTitle !== "" || displayArtist !== ""
  readonly property real durationSec: {
    if (activePlayer && Number(activePlayer.length) > 0) return Number(activePlayer.length)
    var parsed = Model.parseClockTimeToSec(bridgeState.durationText)
    return parsed > 0 ? parsed : 0
  }
  readonly property real displayPosSec: {
    if (seekDragging) return seekPreviewSec
    return Math.max(0, Math.min(durationSec > 0 ? durationSec : 99999, livePosSec))
  }

  readonly property bool barLabelShown: !root.bar || (!root.bar.vertical && root.showTrackInBar && root.displayTitle !== "")
  readonly property string compactBarText: root.displayTitle + (root.displayArtist ? " · " + root.displayArtist : "")
  readonly property real scrollingDurationMs: Math.max(6000, pillTextProbe.implicitWidth * 25)

  implicitWidth: pillRow.implicitWidth + Style.space(14)
  implicitHeight: barSize

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
  }

  PwObjectTracker {
    objects: root.chromeStreams
  }

  ShellIpc {
    target: "han.spotify"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function playPause(): void { root.togglePlayback() }
    function next(): void { root.skipNext() }
    function previous(): void { root.skipPrevious() }
    function toggleWindow(): void { root.toggleSpotifyWindow() }
  }

  function kindLabel(kind) {
    if (kind === "liked") return strings.t("library.kind.liked")
    if (kind === "album") return strings.t("library.kind.album")
    if (kind === "artist") return strings.t("library.kind.artist")
    if (kind === "podcast") return strings.t("library.kind.podcast")
    return strings.t("library.kind.playlist")
  }

  function buildTooltip() {
    var msg = root.hasTrack
      ? (root.displayTitle + (root.displayArtist ? " — " + root.displayArtist : ""))
      : strings.t("widget.tooltipIdle")
    return Model.neutralizeMarkup(msg)
  }

  function open() {
    if (root.panelOpened) return
    root.panelOpened = true
    syncPositionFromSource()
    root.connectPollCount = 0
    root.libraryRetryCount = 0
    runStatusCmd("status")
    if (root.bridgeConnected) {
      enqueueRpc("getState", { includeLibrary: true })
      if (root.activeTab === "queue") {
        enqueueRpc("getQueue", {})
      } else if (root.activeTab === "library" && root.currentContext && (!Array.isArray(root.currentContext.tracks) || root.currentContext.tracks.length === 0)) {
        openContextCached(root.currentContext.href, root.currentContext.title, -1, true)
      }
    }
  }

  function close() {
    if (!root.panelOpened) return
    root.panelOpened = false
    searchDebounce.stop()
  }

  function togglePanel() {
    if (root.panelOpened) root.close()
    else root.open()
  }

  function closeForPopoutSwitch() {
    root.popoutSwitchClosing = true
    root.close()
    Qt.callLater(function() { root.popoutSwitchClosing = false })
  }

  function syncPositionFromSource() {
    if (root.seekDragging) return
    if (Date.now() - root.lastManualSeekMs < 1200) return
    if (root.activePlayer && root.activePlayer.positionSupported) {
      root.livePosSec = Math.max(0, Number(root.activePlayer.position) || 0)
    } else {
      var parsed = Model.parseClockTimeToSec(root.bridgeState.positionText)
      if (parsed >= 0) root.livePosSec = parsed
    }
  }

  function openContextCached(href, title, rowIndex, forceRefresh) {
    var cleanHref = Model.sanitizeHref(href)
    var cleanTitle = Model.sanitizeText(title, 100)
    var cached = (!forceRefresh && cleanHref && root.contextCache) ? root.contextCache[cleanHref] : null
    if (cached && Array.isArray(cached.tracks) && cached.tracks.length > 0) {
      root.currentContext = {
        href: cached.href,
        title: cached.title || cleanTitle,
        tracks: cached.tracks
      }
      if ((Date.now() - (cached.ts || 0)) > 45000) {
        enqueueRpc("openContext", {
          href: cleanHref,
          title: cleanTitle,
          rowIndex: typeof rowIndex === "number" ? rowIndex : -1
        })
      }
      return
    }
    if (cleanHref) {
      root.currentContext = { href: cleanHref, title: cleanTitle, tracks: [] }
    }
    enqueueRpc("openContext", {
      href: cleanHref,
      title: cleanTitle,
      rowIndex: typeof rowIndex === "number" ? rowIndex : -1,
      fastInitial: !forceRefresh,
      forceRefresh: forceRefresh === true
    })
  }

  function resetOfflineBridgeData(clearLists) {
    root.bridgeState = Model.sanitizeBridgeState(null)
    root.livePosSec = 0
    root.libraryRetryCount = 0
    root.libraryReady = false
    if (clearLists) {
      root.libraryItems = []
      root.currentContext = null
      root.contextCache = ({})
      root.queueTracks = []
      root.searchResults = { query: "", tracks: [], collections: [] }
      root.rpcErrorBanner = ""
    }
  }

  function runStatusCmd(subcmd, extraArgs) {
    if (root.isPreviewMode) return
    if (statusProc.running) {
      // Never swallow an explicit user action behind an in-flight passive status check.
      if (subcmd !== "status" || root.pendingStatusAction === "") {
        root.pendingStatusAction = subcmd
        root.pendingStatusArgs = Array.isArray(extraArgs) ? extraArgs : []
      }
      return
    }
    if (subcmd === "restart-prewarm") root.restartingChrome = true
    if (subcmd === "ensure" || subcmd === "restart-prewarm") {
      root.connectPollCount = 0
      root.libraryRetryCount = 0
    }
    var cmd = ["python3", "-S", root.ctlPath, subcmd]
    if (Array.isArray(extraArgs)) cmd = cmd.concat(extraArgs)
    statusProc.stdoutBuffer = ""
    statusProc.lastAction = subcmd
    statusProc.command = cmd
    statusProc.running = true
  }

  function enqueueRpc(method, params) {
    if (root.isPreviewMode) return
    var p = params || {}
    if (method === "getLibrary" || method === "getState") root.libraryLoading = true
    if (method === "openContext") root.contextLoading = true
    if (method === "search") root.searchLoading = true
    if (method === "getQueue") root.queueLoading = true

    // Replace queued duplicate read/search calls with the newest one to prevent lag.
    var nextQueue = []
    for (var i = 0; i < root.rpcQueue.length; i++) {
      if (root.rpcQueue[i].method !== method) nextQueue.push(root.rpcQueue[i])
    }
    nextQueue.push({ method: method, params: p })
    root.rpcQueue = nextQueue
    pumpRpcQueue()
  }

  function pumpRpcQueue() {
    if (rpcProc.running || root.rpcQueue.length === 0) return
    var job = root.rpcQueue.shift()
    root.activeRpcMethod = job.method
    root.activeRpcParams = job.params || {}
    rpcProc.stdoutBuffer = ""
    rpcProc.command = ["python3", "-S", root.ctlPath, "rpc", job.method, JSON.stringify(job.params || {})]
    rpcProc.running = true
  }

  function togglePlayback() {
    if (root.activePlayer) {
      if (root.isPlaying && root.activePlayer.canPause) { root.activePlayer.pause(); return }
      if (!root.isPlaying && root.activePlayer.canPlay) { root.activePlayer.play(); return }
      if (root.activePlayer.canTogglePlaying) { root.activePlayer.togglePlaying(); return }
    }
    if (root.bridgeConnected) {
      enqueueRpc("playPause", {})
      return
    }
    runStatusCmd("ensure")
  }

  function skipNext() {
    if (root.activePlayer && root.activePlayer.canGoNext) {
      root.activePlayer.next()
    } else if (root.bridgeConnected) {
      enqueueRpc("next", {})
    }
  }

  function skipPrevious() {
    if (root.activePlayer && root.activePlayer.canGoPrevious) {
      root.activePlayer.previous()
    } else if (root.bridgeConnected) {
      enqueueRpc("previous", {})
    }
  }

  function seekToSeconds(targetSec) {
    if (root.durationSec <= 0) return
    var clamped = Math.max(0, Math.min(root.durationSec, Number(targetSec) || 0))
    root.livePosSec = clamped
    root.lastManualSeekMs = Date.now()
    if (root.bridgeConnected) {
      root.enqueueRpc("seekTo", {
        seconds: clamped,
        duration: root.durationSec,
        fraction: clamped / root.durationSec
      })
      return
    }
    if (root.activePlayer && root.activePlayer.canSeek) {
      root.activePlayer.position = clamped
    }
  }

  function setStreamVolume(val) {
    if (!root.activeStream || !root.activeStream.audio) return
    var clamped = Math.max(0, Math.min(1, Number(val) || 0))
    root.activeStream.audio.volume = clamped
    if (clamped > 0 && root.activeStream.audio.muted) {
      root.activeStream.audio.muted = false
    }
  }

  function toggleStreamMute() {
    if (!root.activeStream || !root.activeStream.audio) return
    root.activeStream.audio.muted = !root.activeStream.audio.muted
  }

  function launchInBackground() {
    runStatusCmd("ensure")
  }

  function toggleSpotifyWindow() {
    runStatusCmd("toggle-window")
  }

  function triggerSearch(q) {
    var cleanQ = Model.sanitizeText(q, 120)
    root.searchQuery = cleanQ
    if (!cleanQ) {
      root.searchLoading = false
      root.searchResults = { query: "", tracks: [], collections: [] }
      return
    }
    root.rpcErrorBanner = ""
    enqueueRpc("search", { query: cleanQ })
  }

  function applyStatusPayload(st) {
    if (!st || typeof st !== "object") return
    var wasBridgeConnected = root.bridgeConnected
    root.statusInitialized = true
    root.windowExists = st.windowExists === true
    root.windowWorkspace = String(st.windowWorkspace || "")
    root.bridgeSocketPresent = st.bridgeSocketPresent === true
    root.chromeRunning = st.chromeRunning === true
    root.extensionLoaded = st.extensionLoaded === true
    root.needsChromeRestart = st.needsChromeRestart === true
    root.needsExtensionSetup = st.needsExtensionSetup === true

    if (!root.bridgeSocketPresent) {
      root.resetOfflineBridgeData(!root.windowExists)
      return
    }

    root.connectPollCount = 0
    if (!wasBridgeConnected) {
      root.enqueueRpc("getState", { includeLibrary: true })
      if (root.panelOpened && root.activeTab === "queue") {
        root.enqueueRpc("getQueue", {})
      } else if (root.panelOpened && root.activeTab === "library" && root.currentContext && (!Array.isArray(root.currentContext.tracks) || root.currentContext.tracks.length === 0)) {
        root.openContextCached(root.currentContext.href, root.currentContext.title, -1, true)
      }
    }
  }

  function applyBridgeJson(rawText) {
    if (!rawText || !String(rawText).trim()) return
    try {
      var parsed = JSON.parse(rawText)
      var st = Model.sanitizeBridgeState(parsed)
      // Ignore unverified stale state on disk until the live Unix bridge socket is confirmed open.
      if (!root.statusInitialized || !root.bridgeSocketPresent) {
        if (st.connected) root.runStatusCmd("status")
        return
      }
      if (!st.connected) {
        root.resetOfflineBridgeData(!st.tabOpen)
        root.runStatusCmd("status")
        return
      }
      root.bridgeState = st
      if (Array.isArray(st.library) && st.library.length > 0) {
        root.libraryItems = st.library
      }
      if (!root.activePlayer || !root.activePlayer.positionSupported) {
        syncPositionFromSource()
      }
    } catch (_err) {}
  }

  Component.onCompleted: {
    if (!isPreviewMode) {
      runStatusCmd("status")
    }
  }

  Connections {
    target: root.bar
    function onSessionLockedChanged() {
      if (root.bar && root.bar.sessionLocked && root.panelOpened) {
        root.close()
      } else if (root.bar && !root.bar.sessionLocked && !root.isPreviewMode) {
        root.runStatusCmd("status")
      }
    }
  }

  onDisplayTitleChanged: syncPositionFromSource()
  onIsPlayingChanged: syncPositionFromSource()

  Connections {
    target: root.activePlayer
    function onPositionChanged() { root.syncPositionFromSource() }
  }

  Timer {
    id: positionTick
    interval: 1000
    repeat: true
    running: root.panelOpened && root.isPlaying && !root.seekDragging
    onTriggered: {
      if (root.activePlayer && root.activePlayer.positionSupported) {
        root.livePosSec = Math.max(0, Number(root.activePlayer.position) || 0)
      } else {
        root.livePosSec = root.livePosSec + 1
      }
    }
  }

  Timer {
    id: searchDebounce
    interval: 220
    repeat: false
    onTriggered: root.triggerSearch(root.searchQuery)
  }

  Timer {
    id: postRestartSync
    interval: 1800
    repeat: false
    onTriggered: {
      root.runStatusCmd("status")
      if (root.bridgeConnected) root.enqueueRpc("getState", { includeLibrary: true })
    }
  }

  Timer {
    id: bridgeConnectTimer
    interval: 650
    repeat: true
    running: !root.isPreviewMode && root.windowExists && !root.bridgeConnected && root.connectPollCount < 15
    onTriggered: {
      root.connectPollCount = root.connectPollCount + 1
      root.runStatusCmd("status")
    }
  }

  Timer {
    id: postLibraryRetry
    interval: 1200
    repeat: false
    onTriggered: {
      if (root.bridgeConnected && !root.libraryReady && root.libraryRetryCount < 3) {
        root.libraryRetryCount = root.libraryRetryCount + 1
        root.enqueueRpc("getLibrary", {})
      }
    }
  }

  FileView {
    id: bridgeStateFile
    path: root.bridgeStatePath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.applyBridgeJson(text())
  }

  Process {
    id: statusProc
    property string stdoutBuffer: ""
    property string lastAction: ""
    stdout: SplitParser {
      onRead: function(line) { statusProc.stdoutBuffer += line + "\n" }
    }
    onExited: function(exitCode) {
      var wasRestart = statusProc.lastAction === "restart-prewarm"
      statusProc.lastAction = ""
      root.restartingChrome = false
      if (exitCode === 0 && statusProc.stdoutBuffer.trim()) {
        try {
          var reply = JSON.parse(statusProc.stdoutBuffer.trim())
          if (reply && reply.status) root.applyStatusPayload(reply.status)
        } catch (_err) {}
      }
      if (wasRestart) postRestartSync.restart()
      if (root.pendingStatusAction !== "") {
        var nextAct = root.pendingStatusAction
        var nextArgs = root.pendingStatusArgs
        root.pendingStatusAction = ""
        root.pendingStatusArgs = []
        root.runStatusCmd(nextAct, nextArgs)
      }
    }
  }

  Process {
    id: rpcProc
    property string stdoutBuffer: ""
    stdout: SplitParser {
      onRead: function(line) { rpcProc.stdoutBuffer += line + "\n" }
    }
    onExited: function(exitCode) {
      var method = root.activeRpcMethod
      var reqParams = root.activeRpcParams || {}
      root.activeRpcMethod = ""
      root.activeRpcParams = ({})

      if (method === "getLibrary" || method === "getState") root.libraryLoading = false
      if (method === "openContext") root.contextLoading = false
      if (method === "search") root.searchLoading = false
      if (method === "getQueue") root.queueLoading = false

      if (exitCode === 0 && rpcProc.stdoutBuffer.trim()) {
        try {
          var reply = JSON.parse(rpcProc.stdoutBuffer.trim())
          if (reply && reply.status) root.applyStatusPayload(reply.status)

          if (reply && reply.ok && reply.result) {
            root.rpcErrorBanner = ""
            var res = reply.result
            if (method === "getState") {
              root.bridgeState = Model.sanitizeBridgeState(res)
              if (res.libraryReady === true) root.libraryReady = true
              if (Array.isArray(res.library)) {
                root.libraryItems = Model.sanitizeLibraryList(res.library, 45)
                if (res.libraryReady !== true && root.libraryItems.length <= 1 && root.libraryRetryCount < 3) {
                  postLibraryRetry.restart()
                }
              }
            } else if (method === "getLibrary") {
              if (res.libraryReady === true) root.libraryReady = true
              root.libraryItems = Model.sanitizeLibraryList(res.library, 45)
              if (res.libraryReady !== true && root.libraryItems.length <= 1 && root.libraryRetryCount < 3) {
                postLibraryRetry.restart()
              }
            } else if (method === "openContext") {
              var ctxObj = {
                href: Model.sanitizeHref(res.href),
                title: Model.sanitizeText(res.title, 100),
                tracks: Model.sanitizeTrackList(res.tracks, 300),
                ts: Date.now()
              }
              var isSilentStage2 = reqParams.silent === true
              if (!isSilentStage2 || (root.currentContext && root.currentContext.href === ctxObj.href)) {
                root.currentContext = ctxObj
              }
              if (res.partial === true && ctxObj.href) {
                root.enqueueRpc("openContext", {
                  href: ctxObj.href,
                  title: ctxObj.title,
                  fastInitial: false,
                  forceRefresh: true,
                  silent: true
                })
              } else if (ctxObj.href && ctxObj.tracks.length > 0) {
                var nextCache = {}
                var keys = Object.keys(root.contextCache || {})
                var keepStart = Math.max(0, keys.length - 11)
                for (var ci = keepStart; ci < keys.length; ci++) {
                  if (keys[ci] !== ctxObj.href) nextCache[keys[ci]] = root.contextCache[keys[ci]]
                }
                nextCache[ctxObj.href] = ctxObj
                root.contextCache = nextCache
              }
            } else if (method === "playContext" && res.context) {
              root.currentContext = {
                href: Model.sanitizeHref(res.context.href),
                title: Model.sanitizeText(res.context.title, 100),
                tracks: Model.sanitizeTrackList(res.context.tracks, 300)
              }
            } else if (method === "search") {
              var qRes = Model.sanitizeText(res.query, 120)
              if (qRes.toLowerCase() === root.searchQuery.trim().toLowerCase()) {
                root.searchResults = {
                  query: qRes,
                  tracks: Model.sanitizeTrackList(res.tracks, 25),
                  collections: Model.sanitizeLibraryList(res.collections, 10)
                }
              }
            } else if (method === "getQueue") {
              root.queueTracks = Model.sanitizeTrackList(res.tracks, 25)
            } else if (res.state) {
              root.bridgeState = Model.sanitizeBridgeState(res.state)
              if (method === "toggleLike") {
                if (root.contextCache && root.contextCache["/collection/tracks"]) {
                  var updatedCache = {}
                  var cKeys = Object.keys(root.contextCache)
                  for (var ui = 0; ui < cKeys.length; ui++) {
                    if (cKeys[ui] !== "/collection/tracks") updatedCache[cKeys[ui]] = root.contextCache[cKeys[ui]]
                  }
                  root.contextCache = updatedCache
                }
                if (root.currentContext && root.currentContext.href === "/collection/tracks") {
                  root.openContextCached("/collection/tracks", root.currentContext.title, -1, true)
                }
              }
            }
          } else if (reply && reply.error) {
            if (reply.error === "bridge_offline" || reply.error === "no_spotify_tab" || reply.error === "host_disconnected" || reply.error.indexOf("socket_error:") === 0) {
              root.runStatusCmd("status")
            } else {
              root.rpcErrorBanner = Model.sanitizeText(reply.error, 80)
            }
          }
        } catch (_err) {}
      }
      root.pumpRpcQueue()
    }
  }

  // Hidden text metric probe so bar pill width never jumps during scroll animation.
  PlainText {
    id: pillTextProbe
    visible: false
    text: root.compactBarText
    font.pixelSize: Style.font.body
  }

  Row {
    id: pillRow
    anchors.centerIn: parent
    spacing: Style.space(6)

    PlainText {
      id: barIcon
      anchors.verticalCenter: parent.verticalCenter
      text: "󰓇"
      color: root.isPlaying
        ? Commons.Color.accent
        : Qt.darker(root.bar ? root.bar.barForeground : Commons.Color.foreground, root.hasTrack ? 1.15 : 1.45)
      font.pixelSize: Style.font.body

      Behavior on color {
        ColorAnimation { duration: Style.duration(160) }
      }
    }

    Item {
      id: scrollClip
      width: root.barLabelShown ? Math.min(root.maxBarWidth, pillTextProbe.implicitWidth) : 0
      height: barIcon.height
      clip: true
      visible: root.barLabelShown
      anchors.verticalCenter: parent.verticalCenter

      PlainText {
        id: barLabelText
        text: root.compactBarText
        color: root.bar ? root.bar.barForeground : Commons.Color.foreground
        font.pixelSize: Style.font.body
        anchors.verticalCenter: parent.verticalCenter
        readonly property bool needsScroll: pillTextProbe.implicitWidth > scrollClip.width
        readonly property bool animating: needsScroll
          && root.isPlaying
          && root.visible
          && !!root.bar
          && !root.bar.barHidden
          && !root.underFullscreen
          && !root.bar.sessionLocked
          && !root.panelOpened
          && !root.bar.vertical
          && !Style.reduceMotion
        width: animating ? pillTextProbe.implicitWidth : scrollClip.width
        elide: animating ? Text.ElideNone : Text.ElideRight

        NumberAnimation on x {
          id: pillScrollAnim
          running: barLabelText.animating
          onRunningChanged: if (!running) barLabelText.x = 0
          loops: Animation.Infinite
          duration: Style.duration(root.scrollingDurationMs)
          from: scrollClip.width
          to: -pillTextProbe.implicitWidth
          easing.type: Easing.Linear
        }
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

    onClicked: function(mouse) {
      if (root.bar) root.bar.hideTooltip(root)
      if (mouse.button === Qt.RightButton) {
        root.toggleSpotifyWindow()
      } else if (mouse.button === Qt.MiddleButton) {
        root.togglePlayback()
      } else {
        root.togglePanel()
      }
    }
    onWheel: function(wheel) {
      if (wheel.angleDelta.y > 0) root.skipPrevious()
      else if (wheel.angleDelta.y < 0) root.skipNext()
    }
    onEntered: if (root.bar) root.bar.showTooltip(root, root.buildTooltip())
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  KeyboardPanel {
    id: panel
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.panelOpened
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(348))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(520))

    content: Component {
      PanelKeyCatcher {
        id: keyCatcher
        anchors.fill: parent
        implicitHeight: mainCol.implicitHeight
        blocked: searchInput.activeFocus

        onCloseRequested: root.close()
        onTabRequested: function(dir) {
          if (root.bar && typeof root.bar.switchPanelFrom === "function") {
            root.bar.switchPanelFrom(root, dir)
          }
        }
        onActivateRequested: root.togglePlayback()
        onTextKey: function(t, _mods) {
          if (t === "/" && root.bridgeConnected) {
            root.activeTab = "search"
            Qt.callLater(function() { searchInput.forceActiveFocus() })
          }
        }

        readonly property color fg: Commons.Color.popups.text
        readonly property color subtle: Qt.darker(fg, 1.35)
        readonly property color mutedText: Qt.darker(fg, 1.65)
        readonly property color hoverFill: Style.hoverFillFor(fg, Commons.Color.accent)
        readonly property color activeTrackFill: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.10)

        function switchTab(tabId) {
          if (tabId !== "search" && searchInput.activeFocus) {
            searchInput.focus = false
            keyCatcher.forceActiveFocus()
          }
          root.activeTab = tabId
          if (!root.bridgeConnected) return
          if (tabId === "library" && (root.libraryItems.length <= 1 || !root.libraryReady)) {
            root.enqueueRpc("getLibrary", {})
          } else if (tabId === "queue") {
            root.enqueueRpc("getQueue", {})
          } else if (tabId === "search") {
            Qt.callLater(function() { searchInput.forceActiveFocus() })
          }
        }

        Column {
          id: mainCol
          width: parent.width
          spacing: Style.space(10)

          // ---- Minimal top micro-header (Omarchy weather/break/adzan style) ----
          RowLayout {
            width: parent.width
            spacing: Style.space(4)

            PlainText {
              Layout.fillWidth: true
              text: (root.bridgeConnected
                ? strings.t("widget.spotify")
                : (strings.t("widget.spotify") + " · " + (root.activePlayer || root.windowExists ? strings.t("status.mprisOnly") : strings.t("status.offline")))).toUpperCase()
              color: keyCatcher.mutedText
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1
              elide: Text.ElideRight
            }

            PanelActionButton {
              visible: root.activeStream !== null
              iconText: root.streamMuted || root.streamVolume <= 0.005 ? "󰝟" : "󰕾"
              tooltipText: Model.neutralizeMarkup(
                strings.t("controls.volume") + " · "
                + (root.streamMuted ? "0%" : (Commons.I18n.formatNumber(Math.round(root.streamVolume * 100), 0) + "%"))
              )
              foreground: root.volumeOpen ? Commons.Color.accent : keyCatcher.subtle
              hoverColor: Commons.Color.accent
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.volumeOpen = !root.volumeOpen
            }

            PanelActionButton {
              iconText: "󰖯"
              tooltipText: Model.neutralizeMarkup(
                !root.windowExists
                  ? strings.t("window.launch")
                  : (root.windowVisibleOnDesktop ? strings.t("window.hide") : strings.t("window.show"))
              )
              foreground: root.windowVisibleOnDesktop ? Commons.Color.accent : keyCatcher.subtle
              hoverColor: Commons.Color.accent
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: {
                if (!root.windowExists) {
                  root.launchInBackground()
                  return
                }
                var showingWindow = !root.windowVisibleOnDesktop
                root.toggleSpotifyWindow()
                if (showingWindow) root.close()
              }
            }
          }

          // ---- One-line setup/restart notice when bridge isn't active yet ----
          Column {
            visible: (root.needsExtensionSetup || root.needsChromeRestart) && !root.bridgeConnected
            width: parent.width
            spacing: Style.space(6)

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              PlainText {
                Layout.fillWidth: true
                text: root.needsExtensionSetup
                  ? strings.t("hero.setupBanner")
                  : strings.t("hero.restartBanner")
                color: keyCatcher.subtle
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }

              Button {
                bordered: false
                selected: true
                foreground: keyCatcher.fg
                fontSize: Style.font.caption
                text: root.needsExtensionSetup
                  ? strings.t("hero.setupButton")
                  : (root.restartingChrome ? strings.t("search.loading") : strings.t("hero.restartButton"))
                enabled: root.needsExtensionSetup || !root.restartingChrome
                opacity: enabled ? 1.0 : 0.5
                horizontalPadding: Style.space(8)
                verticalPadding: Style.space(4)
                onClicked: {
                  if (root.needsExtensionSetup) {
                    root.runStatusCmd("setup-extension")
                    root.close()
                  } else {
                    root.runStatusCmd("restart-prewarm")
                  }
                }
              }
            }

            Rectangle {
              width: parent.width
              height: Style.spacing.hairline
              color: keyCatcher.fg
              opacity: 0.10
            }
          }

          // ---- Calm empty state when Spotify isn't open ----
          Column {
            visible: !root.hasTrack && !root.windowExists
            width: parent.width
            spacing: Style.space(8)

            PlainText {
              width: parent.width
              text: strings.t("hero.startTitle")
              color: keyCatcher.fg
              font.pixelSize: Style.font.subtitle
              font.bold: true
              elide: Text.ElideRight
            }

            PlainText {
              width: parent.width
              text: strings.t("hero.startHint")
              color: keyCatcher.subtle
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            Button {
              bordered: false
              selected: true
              foreground: keyCatcher.fg
              iconText: "󰐊"
              text: strings.t("window.launch")
              onClicked: root.launchInBackground()
            }
          }

          // ---- Clean Now Playing Hero (omarchy.media style, no boxed borders) ----
          RowLayout {
            visible: root.hasTrack || root.windowExists
            width: parent.width
            spacing: Style.space(10)

            Item {
              Layout.preferredWidth: Style.space(52)
              Layout.preferredHeight: Style.space(52)
              clip: true

              Rectangle {
                anchors.fill: parent
                radius: Style.spacing.labelGap
                color: Qt.rgba(keyCatcher.fg.r, keyCatcher.fg.g, keyCatcher.fg.b, 0.06)
                visible: coverArt.status !== Image.Ready
              }

              SizedImage {
                id: coverArt
                anchors.fill: parent
                crop: true
                cache: true
                url: panel.visible && root.panelOpened ? root.displayArtUrl : ""
                visible: String(url) !== ""
              }

              PlainText {
                anchors.centerIn: parent
                visible: coverArt.status !== Image.Ready
                text: "󰝚"
                color: keyCatcher.subtle
                font.pixelSize: Style.font.iconLarge
              }
            }

            Column {
              Layout.fillWidth: true
              spacing: Style.space(2)

              PlainText {
                width: parent.width
                text: root.displayTitle || (root.bridgeState.loggedIn ? strings.t("hero.readyHint") : strings.t("hero.loginHint"))
                color: root.hasTrack ? keyCatcher.fg : keyCatcher.subtle
                font.pixelSize: root.hasTrack ? Style.font.subtitle : Style.font.body
                font.bold: root.hasTrack
                wrapMode: root.hasTrack ? Text.NoWrap : Text.WordWrap
                elide: root.hasTrack ? Text.ElideRight : Text.ElideNone
              }

              PlainText {
                readonly property string metaLine: root.displayArtist + (root.displayAlbum && root.displayAlbum !== root.displayArtist ? (root.displayArtist ? " · " + root.displayAlbum : root.displayAlbum) : "")
                visible: metaLine !== ""
                width: parent.width
                text: metaLine
                color: keyCatcher.subtle
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }
            }

            PanelActionButton {
              visible: root.hasTrack
              iconText: root.bridgeState.liked ? "󰋑" : "󰋕"
              tooltipText: Model.neutralizeMarkup(strings.t("controls.like"))
              foreground: root.bridgeState.liked ? Commons.Color.accent : keyCatcher.fg
              hoverColor: Commons.Color.accent
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              enabled: root.bridgeConnected && root.bridgeState.capabilities.like === true
              onClicked: root.enqueueRpc("toggleLike", {})
            }
          }

          // ---- Seek Slider + Compact Timestamps ----
          Column {
            visible: root.hasTrack
            width: parent.width
            spacing: Style.space(2)

            PanelSlider {
              id: seekSlider
              width: parent.width
              bar: root.bar
              minimum: 0
              maximum: Math.max(1, root.durationSec)
              step: 1
              value: root.displayPosSec
              enabled: root.durationSec > 0 && (root.bridgeConnected || !!(root.activePlayer && root.activePlayer.canSeek))
              opacity: enabled ? 1.0 : 0.45
              onMoved: function(v) {
                root.seekDragging = true
                root.seekPreviewSec = v
              }
              onReleased: function(v) {
                root.seekDragging = false
                root.seekToSeconds(v)
              }
            }

            Item {
              width: parent.width
              implicitHeight: elapsedLabel.implicitHeight

              PlainText {
                id: elapsedLabel
                anchors.left: parent.left
                text: Model.formatTime(root.displayPosSec)
                color: keyCatcher.mutedText
                font.pixelSize: Style.font.caption
              }

              PlainText {
                anchors.right: parent.right
                text: root.durationSec > 0 ? Model.formatTime(root.durationSec) : (root.bridgeState.durationText || "--:--")
                color: keyCatcher.mutedText
                font.pixelSize: Style.font.caption
              }
            }
          }

          // ---- Clean Borderless Transport Controls ----
          Row {
            visible: root.hasTrack || root.windowExists
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.space(10)
            LayoutMirroring.enabled: false
            LayoutMirroring.childrenInherit: true

            PanelActionButton {
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰒟"
              size: Style.space(26)
              fontSize: Style.font.bodySmall
              foreground: root.bridgeState.shuffle ? Commons.Color.accent : keyCatcher.subtle
              hoverColor: Commons.Color.accent
              tooltipText: Model.neutralizeMarkup(strings.t("controls.shuffle"))
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              enabled: root.bridgeConnected && root.bridgeState.capabilities.shuffle === true
              onClicked: root.enqueueRpc("toggleShuffle", {})
            }

            PanelActionButton {
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰒮"
              size: Style.space(30)
              fontSize: Style.font.iconLarge
              foreground: keyCatcher.fg
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              enabled: !!(root.activePlayer && root.activePlayer.canGoPrevious) || root.bridgeConnected
              onClicked: root.skipPrevious()
            }

            Button {
              anchors.verticalCenter: parent.verticalCenter
              iconText: root.isPlaying ? "󰏤" : "󰐊"
              bordered: false
              selected: root.isPlaying
              foreground: keyCatcher.fg
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(5)
              iconSize: Style.font.iconLarge
              enabled: !!root.activePlayer || root.bridgeConnected || !root.windowExists
              onClicked: root.togglePlayback()
            }

            PanelActionButton {
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰒭"
              size: Style.space(30)
              fontSize: Style.font.iconLarge
              foreground: keyCatcher.fg
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              enabled: !!(root.activePlayer && root.activePlayer.canGoNext) || root.bridgeConnected
              onClicked: root.skipNext()
            }

            PanelActionButton {
              anchors.verticalCenter: parent.verticalCenter
              iconText: root.bridgeState.repeat === "track" ? "󰑘" : "󰑖"
              size: Style.space(26)
              fontSize: Style.font.bodySmall
              foreground: root.bridgeState.repeat !== "off" ? Commons.Color.accent : keyCatcher.subtle
              hoverColor: Commons.Color.accent
              tooltipText: Model.neutralizeMarkup(strings.t("controls.repeat"))
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              enabled: root.bridgeConnected && root.bridgeState.capabilities.repeat === true
              onClicked: root.enqueueRpc("cycleRepeat", {})
            }
          }

          // ---- Optional Stream Volume Slider (toggled via top speaker icon) ----
          RowLayout {
            visible: root.volumeOpen && root.activeStream !== null
            width: parent.width
            spacing: Style.space(6)

            PanelActionButton {
              iconText: root.streamMuted || root.streamVolume <= 0.005 ? "󰝟" : "󰕾"
              foreground: root.streamMuted ? Commons.Color.urgent : keyCatcher.subtle
              tooltipText: Model.neutralizeMarkup(strings.t("controls.volume"))
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.toggleStreamMute()
            }

            PanelSlider {
              Layout.fillWidth: true
              bar: root.bar
              minimum: 0
              maximum: 1
              step: 0.05
              value: root.streamMuted ? 0 : root.streamVolume
              onMoved: function(v) { root.setStreamVolume(v) }
              onReleased: function(v) { root.setStreamVolume(v) }
              onRightClicked: root.toggleStreamMute()
            }

            PlainText {
              Layout.preferredWidth: Style.space(32)
              horizontalAlignment: Text.AlignRight
              text: root.streamMuted ? "0%" : (Commons.I18n.formatNumber(Math.round(root.streamVolume * 100), 0) + "%")
              color: keyCatcher.mutedText
              font.pixelSize: Style.font.caption
            }
          }

          // ---- Hairline Divider ----
          Rectangle {
            visible: root.bridgeConnected
            width: parent.width
            height: Style.spacing.hairline
            color: keyCatcher.fg
            opacity: 0.10
          }

          // ---- Clean Text Tabs with Subtle Underline ----
          RowLayout {
            visible: root.bridgeConnected
            width: parent.width
            spacing: Style.space(14)

            Row {
              Layout.fillWidth: true
              spacing: Style.space(14)

              Repeater {
                model: [
                  { id: "library", label: strings.t("tabs.library") },
                  { id: "search", label: strings.t("tabs.search") },
                  { id: "queue", label: strings.t("tabs.queue") }
                ]

                Item {
                  required property var modelData
                  readonly property bool isTabActive: root.activeTab === modelData.id
                  width: tabLabel.implicitWidth
                  height: tabLabel.implicitHeight + Style.space(6)

                  PlainText {
                    id: tabLabel
                    anchors.top: parent.top
                    text: modelData.label
                    color: isTabActive ? keyCatcher.fg : (tabMouse.containsMouse ? keyCatcher.subtle : keyCatcher.mutedText)
                    font.pixelSize: Style.font.bodySmall
                    font.bold: isTabActive
                  }

                  Rectangle {
                    visible: isTabActive
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 2
                    radius: 1
                    color: Commons.Color.accent
                  }

                  MouseArea {
                    id: tabMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: keyCatcher.switchTab(modelData.id)
                  }
                }
              }
            }

            PanelActionButton {
              iconText: "󰑐"
              foreground: keyCatcher.mutedText
              tooltipText: Model.neutralizeMarkup(strings.t("library.refresh"))
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: {
                if (root.activeTab === "library") {
                  if (root.currentContext) root.openContextCached(root.currentContext.href, root.currentContext.title, -1, true)
                  else root.enqueueRpc("getLibrary", {})
                } else if (root.activeTab === "queue") {
                  root.enqueueRpc("getQueue", {})
                } else if (root.activeTab === "search" && root.searchQuery !== "") {
                  root.triggerSearch(root.searchQuery)
                }
              }
            }
          }

          // ---- Search Input ----
          RowLayout {
            visible: root.bridgeConnected && root.activeTab === "search"
            width: parent.width
            spacing: Style.space(6)

            TextField {
              id: searchInput
              Layout.fillWidth: true
              foreground: keyCatcher.fg
              accent: Commons.Color.accent
              placeholderText: strings.t("search.placeholder")
              onTextEdited: {
                root.searchQuery = text
                if (Model.sanitizeText(text, 120).length >= 2) {
                  searchDebounce.restart()
                } else if (text.trim() === "") {
                  searchDebounce.stop()
                  root.searchResults = { query: "", tracks: [], collections: [] }
                }
              }
              onAccepted: {
                searchDebounce.stop()
                root.triggerSearch(text)
              }
              Keys.onEscapePressed: {
                searchInput.focus = false
                keyCatcher.forceActiveFocus()
              }
            }

            PanelActionButton {
              visible: searchInput.text !== ""
              iconText: "󰅖"
              foreground: keyCatcher.subtle
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: {
                searchInput.text = ""
                root.triggerSearch("")
                searchInput.forceActiveFocus()
              }
            }
          }

          // ---- Minimal Drill-down Playlist Header ----
          RowLayout {
            visible: root.bridgeConnected && root.activeTab === "library" && root.currentContext !== null
            width: parent.width
            spacing: Style.space(6)

            PanelActionButton {
              iconText: "󰁍"
              foreground: keyCatcher.subtle
              tooltipText: Model.neutralizeMarkup(strings.t("library.back"))
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.currentContext = null
            }

            PlainText {
              Layout.fillWidth: true
              text: root.currentContext ? root.currentContext.title : ""
              color: keyCatcher.fg
              font.pixelSize: Style.font.bodySmall
              font.bold: true
              elide: Text.ElideRight
            }

            PanelActionButton {
              iconText: "󰐊"
              foreground: Commons.Color.accent
              hoverColor: Commons.Color.accent
              tooltipText: Model.neutralizeMarkup(strings.t("library.playPlaylist"))
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: if (root.currentContext) {
                root.enqueueRpc("playContext", {
                  href: root.currentContext.href,
                  title: root.currentContext.title,
                  forceClick: true
                })
              }
            }
          }

          // ---- Browser Scroll Area (Library / Search / Queue) ----
          Item {
            visible: root.bridgeConnected
            width: parent.width
            height: Math.min(Style.space(224), Math.max(Style.space(52), browserCol.implicitHeight))

            Flickable {
              id: browserFlick
              anchors.fill: parent
              contentWidth: width
              contentHeight: browserCol.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              interactive: contentHeight > height

              SmoothWheel { flickable: browserFlick }

              Column {
                id: browserCol
                width: browserFlick.width
                spacing: Style.space(2)

                // -- Error status --
                PlainText {
                  visible: root.rpcErrorBanner !== ""
                  width: parent.width
                  text: root.rpcErrorBanner
                  color: Commons.Color.urgent
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                // -- LIBRARY ROOT LIST --
                PlainText {
                  visible: root.activeTab === "library" && root.currentContext === null && root.libraryItems.length === 0
                  width: parent.width
                  text: root.libraryLoading ? strings.t("search.loading") : strings.t("library.empty")
                  color: keyCatcher.mutedText
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                }

                Repeater {
                  model: (root.activeTab === "library" && root.currentContext === null) ? root.libraryItems : []

                  Rectangle {
                    required property var modelData
                    width: browserCol.width
                    height: Style.space(38)
                    radius: Style.cornerRadius
                    color: libHover.containsMouse ? keyCatcher.hoverFill : "transparent"

                    RowLayout {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(4)
                      anchors.rightMargin: Style.space(4)
                      spacing: Style.space(8)

                      Item {
                        Layout.preferredWidth: Style.space(28)
                        Layout.preferredHeight: Style.space(28)
                        clip: true

                        Rectangle {
                          anchors.fill: parent
                          radius: Style.spacing.labelGap
                          color: Qt.rgba(keyCatcher.fg.r, keyCatcher.fg.g, keyCatcher.fg.b, 0.06)
                          visible: libThumb.status !== Image.Ready
                        }

                        SizedImage {
                          id: libThumb
                          anchors.fill: parent
                          crop: true
                          cache: true
                          url: panel.visible && root.panelOpened ? modelData.art : ""
                          visible: String(url) !== ""
                        }

                        PlainText {
                          anchors.centerIn: parent
                          visible: libThumb.status !== Image.Ready
                          text: modelData.kind === "liked" ? "󰋑" : "󰌱"
                          color: keyCatcher.subtle
                          font.pixelSize: Style.font.bodySmall
                        }
                      }

                      Column {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 0

                        readonly property string subLabel: {
                          var rawSub = String(modelData.subtitle || "")
                          if (rawSub && rawSub.toLowerCase() !== String(modelData.title || "").toLowerCase()) return rawSub
                          var kindText = root.kindLabel(modelData.kind)
                          if (modelData.kind === "liked" || String(modelData.title || "").toLowerCase() === kindText.toLowerCase()) return ""
                          return kindText
                        }

                        PlainText {
                          width: parent.width
                          text: modelData.title
                          color: keyCatcher.fg
                          font.pixelSize: Style.font.bodySmall
                          elide: Text.ElideRight
                        }

                        PlainText {
                          visible: text !== ""
                          width: parent.width
                          text: parent.subLabel
                          color: keyCatcher.mutedText
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                        }
                      }

                      PanelActionButton {
                        iconText: "󰐊"
                        foreground: Commons.Color.accent
                        hoverColor: Commons.Color.accent
                        tooltipText: Model.neutralizeMarkup(strings.t("library.playPlaylist"))
                        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                        opacity: libHover.containsMouse ? 0.95 : 0.0
                        Behavior on opacity { NumberAnimation { duration: Style.duration(100) } }
                        onClicked: root.enqueueRpc("playContext", {
                          href: modelData.href,
                          title: modelData.title,
                          rowIndex: modelData.rowIndex,
                          forceClick: true
                        })
                      }
                    }

                    MouseArea {
                      id: libHover
                      anchors.fill: parent
                      anchors.rightMargin: Style.space(28)
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.openContextCached(modelData.href, modelData.title, modelData.rowIndex, false)
                    }
                  }
                }

                // -- PLAYLIST TRACKLIST --
                PlainText {
                  visible: root.activeTab === "library" && root.currentContext !== null && root.currentContext.tracks.length === 0
                  width: parent.width
                  text: root.contextLoading ? strings.t("search.loading") : strings.t("queue.empty")
                  color: keyCatcher.mutedText
                  font.pixelSize: Style.font.bodySmall
                }

                Repeater {
                  model: (root.activeTab === "library" && root.currentContext !== null) ? root.currentContext.tracks : []

                  TrackRowItem {
                    fg: keyCatcher.fg
                    subtle: keyCatcher.subtle
                    mutedText: keyCatcher.mutedText
                    hoverFill: keyCatcher.hoverFill
                    activeTrackFill: keyCatcher.activeTrackFill
                    showArt: panel.visible && root.panelOpened && (y + height >= browserFlick.contentY - Style.space(180)) && (y <= browserFlick.contentY + browserFlick.height + Style.space(180))
                    width: browserCol.width
                    onPlayClicked: function(item) {
                      root.enqueueRpc("playRow", {
                        scope: "main",
                        contextHref: root.currentContext ? root.currentContext.href : "",
                        index: item.index,
                        ariaRowIndex: item.ariaRowIndex,
                        href: item.href,
                        trackUri: item.uri,
                        uid: item.uid,
                        title: item.title
                      })
                    }
                  }
                }

                // -- SEARCH RESULTS --
                PlainText {
                  visible: root.activeTab === "search" && root.searchQuery === ""
                  width: parent.width
                  text: strings.t("search.empty")
                  color: keyCatcher.mutedText
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                }

                PlainText {
                  visible: root.activeTab === "search" && root.searchQuery !== "" && root.searchLoading
                  width: parent.width
                  text: strings.t("search.loading")
                  color: keyCatcher.subtle
                  font.pixelSize: Style.font.bodySmall
                }

                PlainText {
                  visible: root.activeTab === "search"
                    && !root.searchLoading
                    && root.searchQuery !== ""
                    && root.searchResults.tracks.length === 0
                    && root.searchResults.collections.length === 0
                  width: parent.width
                  text: strings.t("search.noResults")
                  color: keyCatcher.mutedText
                  font.pixelSize: Style.font.bodySmall
                }

                PlainText {
                  visible: root.activeTab === "search" && !root.searchLoading && root.searchResults.collections.length > 0
                  width: parent.width
                  text: strings.t("search.collections").toUpperCase()
                  color: keyCatcher.mutedText
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  font.letterSpacing: 0.8
                  topPadding: Style.space(2)
                  bottomPadding: Style.space(2)
                }

                Repeater {
                  model: (root.activeTab === "search" && !root.searchLoading) ? root.searchResults.collections : []

                  Rectangle {
                    required property var modelData
                    width: browserCol.width
                    height: Style.space(34)
                    radius: Style.cornerRadius
                    color: colHover.containsMouse ? keyCatcher.hoverFill : "transparent"

                    RowLayout {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(4)
                      anchors.rightMargin: Style.space(6)
                      spacing: Style.space(8)

                      PlainText {
                        text: modelData.kind === "artist" ? "󰠃" : "󰌱"
                        color: keyCatcher.subtle
                        font.pixelSize: Style.font.bodySmall
                      }

                      PlainText {
                        Layout.fillWidth: true
                        text: Model.neutralizeMarkup(modelData.title)
                        color: keyCatcher.fg
                        font.pixelSize: Style.font.bodySmall
                        elide: Text.ElideRight
                      }

                      PlainText {
                        text: root.kindLabel(modelData.kind)
                        color: keyCatcher.mutedText
                        font.pixelSize: Style.font.caption
                      }
                    }

                    MouseArea {
                      id: colHover
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        root.activeTab = "library"
                        root.openContextCached(modelData.href, modelData.title, -1, false)
                      }
                    }
                  }
                }

                PlainText {
                  visible: root.activeTab === "search" && !root.searchLoading && root.searchResults.tracks.length > 0
                  width: parent.width
                  text: strings.t("search.tracks").toUpperCase()
                  color: keyCatcher.mutedText
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  font.letterSpacing: 0.8
                  topPadding: Style.space(4)
                  bottomPadding: Style.space(2)
                }

                Repeater {
                  model: (root.activeTab === "search" && !root.searchLoading) ? root.searchResults.tracks : []

                  TrackRowItem {
                    fg: keyCatcher.fg
                    subtle: keyCatcher.subtle
                    mutedText: keyCatcher.mutedText
                    hoverFill: keyCatcher.hoverFill
                    activeTrackFill: keyCatcher.activeTrackFill
                    showArt: panel.visible && root.panelOpened && (y + height >= browserFlick.contentY - Style.space(180)) && (y <= browserFlick.contentY + browserFlick.height + Style.space(180))
                    width: browserCol.width
                    onPlayClicked: function(item) {
                      root.enqueueRpc("playRow", {
                        scope: "search",
                        index: item.index,
                        href: item.href,
                        trackUri: item.uri,
                        uid: item.uid,
                        title: item.title
                      })
                    }
                  }
                }

                // -- QUEUE LIST --
                PlainText {
                  visible: root.activeTab === "queue" && (root.queueLoading || root.queueTracks.length === 0)
                  width: parent.width
                  text: root.queueLoading ? strings.t("search.loading") : strings.t("queue.empty")
                  color: keyCatcher.mutedText
                  font.pixelSize: Style.font.bodySmall
                }

                Repeater {
                  model: root.activeTab === "queue" ? root.queueTracks : []

                  TrackRowItem {
                    fg: keyCatcher.fg
                    subtle: keyCatcher.subtle
                    mutedText: keyCatcher.mutedText
                    hoverFill: keyCatcher.hoverFill
                    activeTrackFill: keyCatcher.activeTrackFill
                    showArt: panel.visible && root.panelOpened && (y + height >= browserFlick.contentY - Style.space(180)) && (y <= browserFlick.contentY + browserFlick.height + Style.space(180))
                    width: browserCol.width
                    onPlayClicked: function(item) {
                      root.enqueueRpc("playRow", {
                        scope: "queue",
                        index: item.index,
                        href: item.href,
                        title: item.title
                      })
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  component TrackRowItem: Rectangle {
    id: trackItem
    required property var modelData
    readonly property var track: modelData
    required property color fg
    required property color subtle
    required property color mutedText
    required property color hoverFill
    required property color activeTrackFill
    property bool showArt: false
    readonly property bool isActiveTrack: track.isPlaying || (root.displayTitle !== "" && track.title.toLowerCase() === root.displayTitle.toLowerCase())
    signal playClicked(var item)

    height: Style.space(36)
    radius: Style.cornerRadius
    color: rowMouse.containsMouse ? hoverFill : (isActiveTrack ? activeTrackFill : "transparent")

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(4)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(8)

      Item {
        Layout.preferredWidth: Style.space(24)
        Layout.preferredHeight: Style.space(24)
        clip: true

        Rectangle {
          anchors.fill: parent
          radius: Style.spacing.labelGap
          color: Qt.rgba(trackItem.fg.r, trackItem.fg.g, trackItem.fg.b, 0.05)
          visible: trackThumb.status !== Image.Ready
        }

        SizedImage {
          id: trackThumb
          anchors.fill: parent
          crop: true
          cache: true
          url: trackItem.showArt ? trackItem.track.art : ""
          visible: String(url) !== ""
        }

        PlainText {
          anchors.centerIn: parent
          visible: trackThumb.status !== Image.Ready
          text: (trackItem.isActiveTrack && root.isPlaying) ? "󰏤" : "󰐊"
          color: trackItem.isActiveTrack ? Commons.Color.accent : trackItem.subtle
          font.pixelSize: Style.font.caption
        }
      }

      Column {
        Layout.fillWidth: true
        spacing: 0

        PlainText {
          width: parent.width
          text: trackItem.track.title
          color: trackItem.isActiveTrack ? Commons.Color.accent : trackItem.fg
          font.pixelSize: Style.font.bodySmall
          font.bold: trackItem.isActiveTrack
          elide: Text.ElideRight
        }

        PlainText {
          visible: text !== ""
          width: parent.width
          text: trackItem.track.artist
          color: trackItem.mutedText
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      PlainText {
        visible: text !== ""
        text: trackItem.track.duration
        color: trackItem.mutedText
        font.pixelSize: Style.font.caption
      }
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: trackItem.playClicked(trackItem.track)
    }
  }
}
