import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import Quickshell.Services.Mpris
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "PrayerMath.js" as MathLib
import "Hadiths.js" as HadithLib

BarWidget {
  id: root
  moduleName: "han.adzan"

  // Optional preview hooks for `omarchy agent look plugin --set ...`.
  property string previewNextPrayer: ""
  property int previewRemainingSec: -1
  property string previewCity: ""
  property bool previewAudioPlaying: false

  readonly property bool isPreviewMode: previewNextPrayer !== "" || previewRemainingSec >= 0 || previewCity !== "" || previewAudioPlaying

  property bool popupOpen: false
  property bool searchingCity: false
  property string searchDraft: ""
  property string searchActiveQuery: ""
  property var searchResults: []
  property bool searchInFlight: false
  property bool settingsExpanded: false

  property bool detectingLocation: false
  property bool locationLoaded: false
  property var detectedLocation: ({ valid: false, name: "", country: "", latitude: null, longitude: null })
  property var weatherLocation: ({ valid: false, name: "", country: "", latitude: null, longitude: null })

  property var scheduleState: null
  property int remainingSec: 0
  property string hijriLabel: ""
  property bool audioPlaying: false

  property bool startupInitDone: false
  property bool seenInitialTick: false
  property string cachedScheduleKey: ""
  property var cachedEntries: []
  property var cachedTomorrowFajr: null
  property string cachedTomorrowDateKey: ""

  property var resolvedKeys: ({})
  property bool lockStateLoaded: false
  property var writeQueue: []
  property var pausedMediaEntries: []
  property var sharedPausedEntries: []
  property bool pendingMediaResume: false
  property var activeLock: null
  property var lockEval: ({
    locked: false,
    adzanArrived: false,
    preRemainingSec: 0,
    unlockRemainingSec: 0,
    canConfirm: false
  })
  property var activeHadith: null
  property int lockHadithSeed: 0

  property string lastPreAlertKey: ""
  property string lastAdzanAlertKey: ""
  property bool wasOnline: false
  property bool sleeping: false
  property bool lidClosed: false
  property double clockTimeMs: Date.now()
  property double lastWallMs: 0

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

  readonly property bool showCountdown: setting("showCountdown", true) !== false
  readonly property bool autoDetectCity: setting("autoDetectCity", true) !== false
  readonly property string methodId: MathLib.normalizeMethod(setting("method", "kemenag"))
  readonly property string asrJuristic: setting("asrJuristic", "shafii") === "hanafi" ? "hanafi" : "shafii"
  readonly property int ihtiyatMinutes: {
    var raw = setting("ihtiyatMinutes", undefined)
    if (raw === undefined || raw === null) return MathLib.methodMeta(methodId).defaultIhtiyat
    return Math.max(0, Math.min(10, Number(raw) || 0))
  }
  readonly property bool audioEnabled: setting("audioEnabled", true) !== false
  readonly property string audioStyle: setting("audioStyle", "full") === "short" ? "short" : "full"
  readonly property bool notifyOnAdzan: setting("notifyOnAdzan", true) !== false
  readonly property int preReminderMinutes: Math.max(0, Math.min(30, Number(setting("preReminderMinutes", 10)) || 0))
  readonly property bool respectDnd: setting("respectDnd", true) !== false
  readonly property bool prayerLockEnabled: setting("prayerLockEnabled", true) !== false
  readonly property int preLockMinutes: Math.max(0, Math.min(15, Number(setting("preLockMinutes", 5)) || 0))
  readonly property int minPrayerMinutes: Math.max(1, Math.min(20, Number(setting("minPrayerMinutes", 5)) || 5))
  readonly property bool pauseMediaOnLock: setting("pauseMediaOnLock", true) !== false
  readonly property bool resumeMediaAfterLock: setting("resumeMediaAfterLock", true) !== false

  readonly property string fullAudioPath: decodeURIComponent(String(Qt.resolvedUrl("assets/adzan-full.opus")).replace(/^file:\/\//, ""))
  readonly property string shortAudioPath: decodeURIComponent(String(Qt.resolvedUrl("assets/adzan-short.opus")).replace(/^file:\/\//, ""))
  readonly property string stateBaseDir: {
    var base = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    return base + "/han.adzan"
  }
  readonly property string locationCachePath: stateBaseDir + "/location.json"
  readonly property string lockStatePath: stateBaseDir + "/state.json"
  readonly property string schedulePublishPath: stateBaseDir + "/schedule.json"
  readonly property string lockStatusPath: stateBaseDir + "/lock.json"
  readonly property string sharedMediaPausedPath: {
    var base = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    return base + "/han.media/paused.json"
  }
  readonly property string weatherStatePath: {
    var base = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    return base + "/omarchy/settings/weather.json"
  }

  readonly property var pinnedLocation: {
    var city = MathLib.sanitizeText(setting("customCity", ""), 64)
    var lat = Number(setting("customLatitude", null))
    var lon = Number(setting("customLongitude", null))
    if (city === "" || !isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 89 || Math.abs(lon) > 180) {
      return { valid: false, name: "", country: "", latitude: null, longitude: null }
    }
    return {
      valid: true,
      name: city,
      country: MathLib.sanitizeCountryCode(setting("customCountry", "")),
      latitude: Math.round(lat * 100000) / 100000,
      longitude: Math.round(lon * 100000) / 100000
    }
  }

  readonly property var activeLocation: {
    if (!autoDetectCity && pinnedLocation.valid) return pinnedLocation
    if (detectedLocation.valid) return detectedLocation
    if (weatherLocation.valid) return weatherLocation
    if (pinnedLocation.valid) return pinnedLocation
    return { valid: false, name: "", country: "", latitude: null, longitude: null }
  }

  readonly property bool hasLocation: previewCity !== "" || activeLocation.valid === true
  readonly property string displayCity: previewCity !== "" ? previewCity : (activeLocation.valid ? activeLocation.name : "")

  readonly property string nextPrayerId: {
    if (previewNextPrayer !== "") return previewNextPrayer
    if (scheduleState && scheduleState.nextAdzan) return scheduleState.nextAdzan.id
    return ""
  }

  readonly property int displayRemainingSec: previewRemainingSec >= 0 ? previewRemainingSec : remainingSec
  readonly property bool effectiveAudioPlaying: previewAudioPlaying || audioPlaying
  readonly property bool inAdzanWindow: !!(scheduleState && scheduleState.adzanWindowActive)
  readonly property bool isApproaching: hasLocation && (effectiveAudioPlaying || inAdzanWindow || (displayRemainingSec > 0 && displayRemainingSec <= 900))

  readonly property bool showWeatherSuggestion: {
    if (!weatherLocation.valid || !activeLocation.valid) return false
    return MathLib.locationsDiffer(weatherLocation, activeLocation)
  }

  readonly property string barLabelText: {
    if (root.bar && root.bar.vertical) return root.effectiveAudioPlaying ? "󰕾" : "󱠧"
    if (!root.hasLocation) {
      return root.detectingLocation ? "󱠧  ..." : ("󱠧  " + strings.t("widget.noLocation"))
    }
    var icon = root.effectiveAudioPlaying ? "󰕾" : "󱠧"
    if (!root.showCountdown) return icon
    var pName = prayerDisplayName(root.nextPrayerId)
    if (root.effectiveAudioPlaying || root.inAdzanWindow) {
      var activeId = root.inAdzanWindow ? scheduleState.adzanWindowActive.id : root.nextPrayerId
      return icon + "  " + prayerDisplayName(activeId)
    }
    return icon + "  " + pName + " " + MathLib.formatCountdownShort(root.displayRemainingSec)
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

  function prayerDisplayName(id) {
    if (!id) return ""
    return strings.t("prayer." + id)
  }

  function close() {
    popupOpen = false
    searchingCity = false
    searchDraft = ""
    searchResults = []
    searchDebounce.stop()
  }

  function togglePopup() {
    if (popupOpen) {
      close()
    } else {
      popupOpen = true
      searchingCity = false
      if (!weatherLocation.valid) weatherLocationFile.reload()
      updateNow(false)
    }
  }

  function updateSettings(patch) {
    var entry = { id: root.moduleName }
    for (var key in root.settings) {
      if (key !== "id") entry[key] = root.settings[key]
    }
    for (var pKey in patch) {
      if (patch[pKey] === null || patch[pKey] === undefined) {
        delete entry[pKey]
      } else {
        entry[pKey] = patch[pKey]
      }
    }
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, entry)
    }
  }

  function selectCity(loc) {
    if (!loc || !isFinite(loc.latitude) || !isFinite(loc.longitude)) return
    searchingCity = false
    searchDraft = ""
    searchResults = []
    updateSettings({
      autoDetectCity: false,
      customCity: MathLib.sanitizeText(loc.name, 64),
      customCountry: MathLib.sanitizeCountryCode(loc.country || ""),
      customLatitude: loc.latitude,
      customLongitude: loc.longitude
    })
  }

  function enableAutoDetectCity() {
    searchingCity = false
    searchDraft = ""
    searchResults = []
    updateSettings({ autoDetectCity: true })
    detectCity(true)
  }

  function cycleMethod() {
    var list = MathLib.CALC_METHODS
    var idx = 0
    for (var i = 0; i < list.length; i++) {
      if (list[i].id === root.methodId) {
        idx = i
        break
      }
    }
    var next = list[(idx + 1) % list.length]
    updateSettings({
      method: next.id,
      ihtiyatMinutes: next.defaultIhtiyat
    })
  }

  function cycleSetting(key, steps, cur) {
    var next = steps[0]
    for (var i = 0; i < steps.length; i++) {
      if (cur < steps[i]) {
        next = steps[i]
        break
      }
    }
    if (cur >= steps[steps.length - 1]) next = steps[0]
    var patch = {}
    patch[key] = next
    updateSettings(patch)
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
      var merged = MathLib.mergePausedEntries(root.sharedPausedEntries, root.pausedMediaEntries, root.moduleName, nowMs)
      merged = MathLib.mergePausedEntries(merged, captured, root.moduleName, nowMs)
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
    if (root.lockEval && root.lockEval.locked) return
    if (root.sleeping || root.darkLidClosed) {
      root.pendingMediaResume = true
      return
    }
    var nowMs = Date.now()
    var combined = MathLib.mergePausedEntries(root.sharedPausedEntries, root.pausedMediaEntries, root.moduleName, nowMs)
    if (combined.length === 0) {
      root.pendingMediaResume = false
      return
    }
    if (!root.resumeMediaAfterLock) {
      clearSharedPausedMedia()
      return
    }
    var players = Mpris.players && Mpris.players.values ? Mpris.players.values : []
    var toResume = MathLib.pickPlayersToResume(players, combined)
    for (var i = 0; i < toResume.length; i++) {
      toResume[i].play()
    }
    clearSharedPausedMedia()
  }

  function scheduleMediaResume() {
    if (root.isPreviewMode) return
    root.pendingMediaResume = true
    mediaResumeTimer.restart()
  }

  function publishScheduleState() {
    if (!root.activeLocation.valid || !root.cachedEntries || root.cachedEntries.length === 0) return
    var epochs = []
    for (var i = 0; i < root.cachedEntries.length; i++) {
      var e = root.cachedEntries[i]
      if (e.isAdzan) epochs.push({ id: e.id, epochMs: e.epochMs })
    }
    if (root.cachedTomorrowFajr) {
      epochs.push({ id: root.cachedTomorrowFajr.id, epochMs: root.cachedTomorrowFajr.epochMs })
    }
    enqueueJsonWrite(root.schedulePublishPath, { adzanEpochs: epochs })
  }

  function publishLockStatus(activeFlag) {
    enqueueJsonWrite(root.lockStatusPath, { active: activeFlag === true })
  }

  // A shutdown during a lock leaves lock.json active, which would keep han.break dismissed.
  function clearStaleLockStatus() {
    if (root.isPreviewMode || (root.lockEval && root.lockEval.locked)) return
    publishLockStatus(false)
  }

  function saveResolvedState() {
    root.resolvedKeys = MathLib.pruneResolvedKeys(root.resolvedKeys, 16)
    enqueueJsonWrite(root.lockStatePath, { resolvedKeys: root.resolvedKeys })
  }

  function refreshLockEvaluation(nowMs) {
    var canAutoTrigger = root.lockStateLoaded && !root.isPreviewMode && root.seenInitialTick
    var candidates = []
    if (canAutoTrigger && root.cachedEntries) {
      var dateKey = root.scheduleState ? root.scheduleState.dateKey : ""
      for (var i = 0; i < root.cachedEntries.length; i++) {
        var e = root.cachedEntries[i]
        candidates.push({
          id: e.id,
          timeText: e.timeText,
          epochMs: e.epochMs,
          dateKey: dateKey,
          isAdzan: e.isAdzan
        })
      }
      if (root.cachedTomorrowFajr) {
        var f = root.cachedTomorrowFajr
        candidates.push({
          id: f.id,
          timeText: f.timeText,
          epochMs: f.epochMs,
          dateKey: root.cachedTomorrowDateKey,
          isAdzan: f.isAdzan
        })
      }
    }
    var prevLocked = !!(root.lockEval && root.lockEval.locked)
    var prevWasTest = !!(root.activeLock && root.activeLock.isTest)
    var ev = MathLib.evaluateLockState(nowMs, candidates, root.activeLock, root.resolvedKeys, {
      prayerLockEnabled: root.prayerLockEnabled,
      preLockMinutes: root.preLockMinutes,
      minPrayerMinutes: root.minPrayerMinutes,
      audioPlaying: root.audioPlaying
    })
    if (ev.expiredKey) {
      var nextExpiredMap = {}
      for (var ek in root.resolvedKeys) nextExpiredMap[ek] = root.resolvedKeys[ek]
      nextExpiredMap[ev.expiredKey] = "expired"
      root.resolvedKeys = nextExpiredMap
      saveResolvedState()
    }
    root.activeLock = ev.activeLock
    root.lockEval = ev
    if (ev.locked && !prevLocked && ev.activeLock) {
      root.popupOpen = false
      root.searchingCity = false
      if (!ev.activeLock.isTest) {
        root.pendingMediaResume = false
        mediaResumeTimer.stop()
      }
      root.activeHadith = HadithLib.pickHadith(ev.activeLock.id, root.lockHadithSeed)
      root.lockHadithSeed += 1
      if (!ev.activeLock.isTest && root.pauseMediaOnLock && !root.sleeping && !root.darkLidClosed) {
        pauseActiveMedia()
      }
      publishLockStatus(true)
    } else if (!ev.locked && prevLocked) {
      publishLockStatus(false)
      if (!prevWasTest) scheduleMediaResume()
    } else if (!ev.locked && root.pendingMediaResume && !root.sleeping && !root.darkLidClosed) {
      scheduleMediaResume()
    }
  }

  function resolveLock(statusLabel) {
    var cur = root.activeLock
    stopAudio()
    if (cur && cur.key && !cur.isTest) {
      var nextMap = {}
      for (var k in root.resolvedKeys) nextMap[k] = root.resolvedKeys[k]
      nextMap[cur.key] = statusLabel
      root.resolvedKeys = nextMap
      saveResolvedState()
    }
    root.activeLock = null
    refreshLockEvaluation(Date.now())
  }

  function confirmPrayerCompleted() {
    if (!root.lockEval || !root.lockEval.canConfirm) return
    resolveLock("completed")
  }

  function emergencyDismissLock() {
    resolveLock("dismissed")
  }

  function testLock() {
    root.popupOpen = false
    var nowMs = Date.now()
    var targetId = root.nextPrayerId || "dhuhr"
    var timeText = (root.scheduleState && root.scheduleState.nextAdzan) ? root.scheduleState.nextAdzan.timeText : ""
    root.activeLock = MathLib.makeTestLock(nowMs, targetId, timeText)
    refreshLockEvaluation(nowMs)
    scheduleNextTick(new Date(nowMs))
  }

  function isDndActive() {
    if (!root.bar || !root.bar.shell) return false
    var svc = null
    if (typeof root.bar.shell.firstPartyServiceFor === "function")
      svc = root.bar.shell.firstPartyServiceFor("omarchy.notifications")
    if (!svc && typeof root.bar.shell.serviceFor === "function")
      svc = root.bar.shell.serviceFor("omarchy.notifications")
    return !!(svc && svc.doNotDisturb === true)
  }

  function playAdzanAudio(styleOverride) {
    if (root.isPreviewMode) return
    var style = styleOverride || root.audioStyle
    var audioFile = style === "short" ? root.shortAudioPath : root.fullAudioPath
    if (audioProc.running) audioProc.running = false
    audioProc.command = ["pw-play", "--media-role", "Notification", audioFile]
    root.audioPlaying = true
    audioProc.running = true
  }

  function stopAudio() {
    if (audioProc.running) audioProc.running = false
    root.audioPlaying = false
  }

  function sendNotification(title, body, includeStopAction) {
    if (root.isPreviewMode) return
    var argv = [
      "omarchy-notification-send",
      "--app-name=han.adzan",
      "-g", "󱠧",
      "-t", includeStopAction ? "20000" : "9000",
      MathLib.neutralizeMarkup(title),
      MathLib.neutralizeMarkup(body)
    ]
    if (includeStopAction) {
      argv.push("--action", strings.t("notif.stopAction"), "omarchy-shell", "-q", "han.adzan", "stopAudio")
    }
    Util.execArgv(argv)
  }

  function rebuildScheduleFor(nowDate) {
    if (!root.activeLocation.valid) {
      root.cachedScheduleKey = ""
      root.cachedEntries = []
      root.cachedTomorrowFajr = null
      root.scheduleState = null
      return
    }
    var y = nowDate.getFullYear()
    var m = nowDate.getMonth() + 1
    var d = nowDate.getDate()
    var dateKey = MathLib.dateKeyFor(nowDate)
    var key = dateKey + "|" + root.activeLocation.latitude + "|" + root.activeLocation.longitude
      + "|" + root.methodId + "|" + root.asrJuristic + "|" + root.ihtiyatMinutes
      + "|" + nowDate.getTimezoneOffset()

    if (key === root.cachedScheduleKey && root.cachedEntries.length > 0 && root.cachedTomorrowFajr) {
      return
    }

    var opts = {
      method: root.methodId,
      asrJuristic: root.asrJuristic,
      ihtiyatMinutes: root.ihtiyatMinutes
    }
    var tz = -nowDate.getTimezoneOffset() / 60.0
    var today = MathLib.computeDayTimes(y, m, d, root.activeLocation.latitude, root.activeLocation.longitude, tz, opts)
    var tomorrowDate = new Date(y, m - 1, d + 1, 12, 0, 0, 0)
    var tomorrow = MathLib.computeDayTimes(
      tomorrowDate.getFullYear(),
      tomorrowDate.getMonth() + 1,
      tomorrowDate.getDate(),
      root.activeLocation.latitude,
      root.activeLocation.longitude,
      -tomorrowDate.getTimezoneOffset() / 60.0,
      opts
    )

    root.cachedEntries = today.entries
    root.cachedTomorrowFajr = tomorrow.entries[1]
    root.cachedTomorrowDateKey = tomorrow.dateKey
    root.cachedScheduleKey = key
    root.hijriLabel = MathLib.hijriDateParts(nowDate).label
    if (!root.isPreviewMode) publishScheduleState()
  }

  function updateNow(allowAlerts) {
    if (!root.activeLocation.valid) {
      root.scheduleState = null
      root.remainingSec = 0
      tickTimer.stop()
      return
    }

    var now = new Date()
    var nowMs = now.getTime()
    if (root.lastWallMs > 0 && Math.abs(nowMs - root.lastWallMs) > Math.max(90000, tickTimer.interval + 20000)) {
      if (root.audioPlaying) stopAudio()
    }
    root.lastWallMs = nowMs
    root.clockTimeMs = nowMs

    rebuildScheduleFor(now)
    var dateKey = MathLib.dateKeyFor(now)
    var stateObj = MathLib.evaluateScheduleEntries(
      nowMs,
      dateKey,
      root.cachedEntries,
      root.cachedTomorrowFajr,
      root.cachedTomorrowDateKey
    )
    var adzanWindowActive = stateObj.adzanWindowActive
    var nextAdzan = stateObj.nextAdzan

    root.scheduleState = stateObj
    root.remainingSec = nextAdzan ? nextAdzan.remainingSec : 0

    if (allowAlerts && root.seenInitialTick && !root.isPreviewMode) {
      if (adzanWindowActive && adzanWindowActive.elapsedSec <= 90) {
        var adzanKey = adzanWindowActive.dateKey + ":" + adzanWindowActive.id
        if (root.lastAdzanAlertKey !== adzanKey) {
          root.lastAdzanAlertKey = adzanKey
          var pName = prayerDisplayName(adzanWindowActive.id)
          var cityName = root.displayCity || ""
          var willPlayAudio = root.audioEnabled && !root.sleeping && !root.darkLidClosed && (!root.respectDnd || !isDndActive())
          if (willPlayAudio) playAdzanAudio(root.audioStyle)
          if (root.notifyOnAdzan) {
            sendNotification(
              strings.t("notif.nowTitle").arg(pName).arg(adzanWindowActive.timeText),
              strings.t("notif.nowBody").arg(pName).arg(cityName),
              willPlayAudio
            )
          }
        }
      }

      if (nextAdzan && root.preReminderMinutes > 0) {
        var leadSec = root.preReminderMinutes * 60
        if (nextAdzan.remainingSec <= leadSec && nextAdzan.remainingSec > leadSec - 65) {
          var preKey = nextAdzan.dateKey + ":" + nextAdzan.id + ":" + root.preReminderMinutes
          if (root.lastPreAlertKey !== preKey) {
            root.lastPreAlertKey = preKey
            var nextName = prayerDisplayName(nextAdzan.id)
            var minsLeft = Math.max(1, Math.ceil(nextAdzan.remainingSec / 60))
            sendNotification(
              strings.t("notif.preTitle").arg(nextName).arg(Commons.I18n.formatNumber(minsLeft)),
              strings.t("notif.preBody").arg(nextName).arg(nextAdzan.timeText).arg(root.displayCity || ""),
              false
            )
          }
        }
      }
    }

    if (!root.seenInitialTick) {
      root.seenInitialTick = true
      if (adzanWindowActive) root.lastAdzanAlertKey = adzanWindowActive.dateKey + ":" + adzanWindowActive.id
    }

    refreshLockEvaluation(nowMs)
    scheduleNextTick(now)
  }

  function scheduleNextTick(nowDate) {
    if (root.isPreviewMode || root.sleeping || (!root.activeLocation.valid && !(root.lockEval && root.lockEval.locked))) {
      tickTimer.stop()
      return
    }
    var sec = root.remainingSec
    var lockLeadSec = root.prayerLockEnabled ? (root.preLockMinutes * 60 + 5) : 0
    var fastThresholdSec = Math.max(300, lockLeadSec)
    var nextMs
    if ((root.lockEval && root.lockEval.locked) || sec <= fastThresholdSec || root.inAdzanWindow || root.audioPlaying) {
      nextMs = Math.max(250, 1000 - nowDate.getMilliseconds() + 30)
    } else {
      var toMinMs = (60 - nowDate.getSeconds()) * 1000 - nowDate.getMilliseconds() + 60
      var toFastPhaseMs = (sec - fastThresholdSec) * 1000 + 60
      nextMs = Math.max(250, Math.min(toMinMs, toFastPhaseMs))
    }
    tickTimer.interval = nextMs
    tickTimer.restart()
  }

  function detectCity(force) {
    if (root.isPreviewMode) return
    if (geoProc.running) return
    if (!force && !root.autoDetectCity) return
    root.detectingLocation = true
    geoProc.running = true
  }

  function saveCachedLocation(loc) {
    if (!loc || !loc.valid) return
    enqueueJsonWrite(root.locationCachePath, {
      name: loc.name,
      country: loc.country,
      latitude: loc.latitude,
      longitude: loc.longitude
    })
  }

  function requestCitySearch() {
    var q = searchDraft.trim()
    if (q.length < 2) {
      searchResults = []
      return
    }
    if (geocodeProc.running) return
    startCitySearch(q)
  }

  function startCitySearch(query) {
    searchActiveQuery = query
    searchInFlight = true
    var url = "https://geocoding-api.open-meteo.com/v1/search?name="
      + encodeURIComponent(query)
      + "&count=6&language=en&format=json"
    geocodeProc.command = [
      "curl", "-fsS", "--max-time", "5",
      "-A", "omarchy-shell (+https://github.com/omacom/omarchy)",
      url
    ]
    geocodeProc.running = true
  }

  function buildTooltip() {
    if (!root.hasLocation) {
      return MathLib.neutralizeMarkup(strings.t("widget.noLocation") + " · " + strings.t("widget.tooltipHint"))
    }
    var lines = []
    if (root.effectiveAudioPlaying) {
      lines.push(strings.t("widget.tooltipAudioPlaying"))
    }
    if (root.nextPrayerId !== "" && root.scheduleState && root.scheduleState.nextAdzan) {
      var n = root.scheduleState.nextAdzan
      lines.push(
        strings.t("widget.tooltipLine")
          .arg(prayerDisplayName(n.id))
          .arg(n.timeText)
          .arg(MathLib.formatCountdownLong(root.displayRemainingSec))
      )
    }
    lines.push(
      strings.t("widget.tooltipCity")
        .arg(root.displayCity)
        .arg(MathLib.methodMeta(root.methodId).name)
    )
    lines.push(strings.t("widget.tooltipHint"))
    return lines.map(function(line) { return MathLib.neutralizeMarkup(line) }).join("\n")
  }

  function statusJson() {
    return JSON.stringify({
      hasLocation: root.hasLocation,
      city: root.displayCity,
      nextPrayer: root.nextPrayerId,
      remainingSec: root.remainingSec,
      locked: !!(root.lockEval && root.lockEval.locked),
      canConfirm: !!(root.lockEval && root.lockEval.canConfirm),
      adzanArrived: !!(root.lockEval && root.lockEval.adzanArrived),
      audioPlaying: root.audioPlaying,
      sleeping: root.sleeping,
      lidClosed: root.lidClosed,
      darkLidClosed: root.darkLidClosed
    })
  }

  function initStartup() {
    if (root.startupInitDone) return
    root.startupInitDone = true
    if (root.isPreviewMode) {
      root.hijriLabel = MathLib.hijriDateParts(new Date()).label
      return
    }
    cachedLocationFile.reload()
    weatherLocationFile.reload()
    lockStateFile.reload()
    sharedPausedFile.reload()
    lidInitProc.running = true
    sleepMonitorProc.running = true
    wasOnline = Networking.connectivity === NetworkConnectivity.Full
    if (root.autoDetectCity) startupGeoTimer.restart()
  }

  onActiveLocationChanged: {
    root.cachedScheduleKey = ""
    if (root.activeLocation.valid) updateNow(false)
  }
  onMethodIdChanged: {
    root.cachedScheduleKey = ""
    if (root.activeLocation.valid) updateNow(false)
  }
  onAsrJuristicChanged: {
    root.cachedScheduleKey = ""
    if (root.activeLocation.valid) updateNow(false)
  }
  onIhtiyatMinutesChanged: {
    root.cachedScheduleKey = ""
    if (root.activeLocation.valid) updateNow(false)
  }
  onAutoDetectCityChanged: {
    if (autoDetectCity && !isPreviewMode) detectCity(false)
  }

  readonly property bool online: Networking.connectivity === NetworkConnectivity.Full
  onOnlineChanged: {
    if (online && !wasOnline && root.autoDetectCity && !root.isPreviewMode) {
      detectCity(false)
    }
    wasOnline = online
  }

  onBarChanged: if (root.bar) root.initStartup()
  Component.onCompleted: root.initStartup()
  Component.onDestruction: {
    root.stopAudio()
    startupGeoTimer.stop()
    tickTimer.stop()
    mediaResumeTimer.stop()
    lidInitProc.running = false
    sleepMonitorProc.running = false
  }

  FileView {
    id: cachedLocationFile
    path: root.locationCachePath
    watchChanges: false
    printErrors: false
    onLoaded: {
      root.locationLoaded = true
      var parsed = MathLib.parseLocationPayload(text())
      if (parsed.valid && !root.detectedLocation.valid) {
        root.detectedLocation = parsed
      }
      root.updateNow(false)
    }
    onLoadFailed: {
      root.locationLoaded = true
      root.updateNow(false)
    }
  }

  FileView {
    id: lockStateFile
    path: root.lockStatePath
    watchChanges: false
    printErrors: false
    onLoaded: {
      try {
        var obj = JSON.parse(text())
        if (obj && obj.resolvedKeys && typeof obj.resolvedKeys === "object") {
          root.resolvedKeys = MathLib.pruneResolvedKeys(obj.resolvedKeys, 16)
        }
      } catch (e) {}
      root.lockStateLoaded = true
      root.updateNow(false)
      root.clearStaleLockStatus()
    }
    onLoadFailed: {
      root.lockStateLoaded = true
      root.updateNow(false)
      root.clearStaleLockStatus()
    }
  }

  FileView {
    id: weatherLocationFile
    path: root.weatherStatePath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var parsed = MathLib.parseLocationPayload(text())
      if (parsed.valid) {
        root.weatherLocation = parsed
        root.updateNow(false)
      }
    }
  }

  Process {
    id: geoProc
    command: ["curl", "-fsS", "--max-time", "5", "https://geo.omarchy.org/"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.detectingLocation = false
        var parsed = MathLib.parseLocationPayload(text)
        if (parsed.valid) {
          var changed = MathLib.locationsDiffer(parsed, root.detectedLocation)
          root.detectedLocation = parsed
          if (changed) root.saveCachedLocation(parsed)
          root.updateNow(false)
        }
      }
    }
    onExited: root.detectingLocation = false
  }

  Process {
    id: fileWriteProc
    onExited: root.pumpWriteQueue()
  }

  Process {
    id: geocodeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.searchInFlight = false
        root.searchResults = root.searchingCity ? MathLib.parseGeocodingResults(text) : []
        var latest = root.searchDraft.trim()
        if (root.searchingCity && latest.length >= 2 && latest !== root.searchActiveQuery) {
          Qt.callLater(function () { root.startCitySearch(latest) })
        }
      }
    }
    onExited: root.searchInFlight = false
  }

  Process {
    id: audioProc
    onExited: {
      root.audioPlaying = false
      if (root.lockEval && root.lockEval.locked) {
        root.refreshLockEvaluation(Date.now())
      }
    }
  }

  Timer {
    id: startupGeoTimer
    interval: 600
    repeat: false
    onTriggered: root.detectCity(false)
  }

  Timer {
    id: tickTimer
    repeat: false
    onTriggered: root.updateNow(true)
  }

  Timer {
    id: searchDebounce
    interval: 280
    repeat: false
    onTriggered: root.requestCitySearch()
  }

  Connections {
    target: Quickshell
    function onScreensChanged() {
      if (!root.isPreviewMode && root.hasLocation) {
        root.updateNow(true)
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
        root.sharedPausedEntries = MathLib.prunePausedEntries(list, Date.now(), 4 * 3600 * 1000)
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
          root.stopAudio()
          root.close()
        } else if (s.indexOf("PrepareForSleep (false") !== -1) {
          root.sleeping = false
          lidInitProc.running = true
          if (!root.isPreviewMode) root.updateNow(true)
        } else if (s.indexOf("LidClosed") !== -1) {
          if (s.indexOf("<true>") !== -1) {
            root.lidClosed = true
            if (root.darkLidClosed) {
              root.stopAudio()
              root.close()
            }
          } else if (s.indexOf("<false>") !== -1) {
            root.lidClosed = false
            if (!root.isPreviewMode) root.updateNow(true)
          }
        }
      }
    }
  }

  ShellIpc {
    target: "han.adzan"
    function stopAudio(): void { root.stopAudio() }
    function testAudio(): void { root.playAdzanAudio(root.audioStyle) }
    function testLock(): void { root.testLock() }
    function confirmPrayer(): void { root.confirmPrayerCompleted() }
    function emergencyDismiss(): void { root.emergencyDismissLock() }
    function refresh(): void { root.detectCity(true) }
    function open(): void { if (!root.popupOpen) root.togglePopup() }
    function close(): void { root.close() }
    function toggle(): void { root.togglePopup() }
    function status(): string { return root.statusJson() }
  }

  LockOverlay {
    active: !!(root.lockEval && root.lockEval.locked)
    isPreview: !!(root.activeLock && root.activeLock.isTest)
    adzanArrived: !!(root.lockEval && root.lockEval.adzanArrived)
    audioPlaying: root.audioPlaying
    canConfirm: !!(root.lockEval && root.lockEval.canConfirm)
    prayerName: root.activeLock ? root.prayerDisplayName(root.activeLock.id) : ""
    prayerTimeText: root.activeLock ? (root.activeLock.timeText || "") : ""
    cityName: root.displayCity
    preRemainingSec: root.lockEval ? root.lockEval.preRemainingSec : 0
    unlockRemainingSec: root.lockEval ? root.lockEval.unlockRemainingSec : 0
    currentTimeMs: root.clockTimeMs
    hadith: root.activeHadith
    strings: strings
    fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
    onConfirmCompleted: root.confirmPrayerCompleted()
    onEmergencyDismissed: root.emergencyDismissLock()
    onStopAudioRequested: root.stopAudio()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barLabelText
    centerFigures: false
    active: root.isApproaching
    dimmed: !root.hasLocation
    tooltipText: root.buildTooltip()
    onPressed: function (mouseButton) {
      if (mouseButton === Qt.RightButton || mouseButton === Qt.MiddleButton) {
        if (root.effectiveAudioPlaying) {
          root.stopAudio()
        } else {
          root.playAdzanAudio(root.audioStyle)
        }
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
    contentWidth: popup.fittedContentWidth(Style.space(324))
    contentHeight: popup.fittedContentHeight(cardColumn.implicitHeight, Style.space(620))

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

        // ---------- Open Hero (Omarchy weather/power style) ----------
        Column {
          width: parent.width
          spacing: Style.space(4)

          // Clickable uppercase location strip + subtle borderless utility icons
          RowLayout {
            width: parent.width
            spacing: Style.space(4)

            Item {
              Layout.fillWidth: true
              implicitHeight: cityMetaRow.implicitHeight

              Row {
                id: cityMetaRow
                spacing: Style.space(5)
                anchors.verticalCenter: parent.verticalCenter

                PlainText {
                  text: root.autoDetectCity ? "󰍎" : "󰆤"
                  color: cityEditMouse.containsMouse ? Commons.Color.popups.text : Qt.darker(Commons.Color.popups.text, 1.45)
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }

                PlainText {
                  text: (root.hasLocation ? root.displayCity : strings.t("widget.noLocation")).toUpperCase()
                  color: cityEditMouse.containsMouse ? Commons.Color.popups.text : Qt.darker(Commons.Color.popups.text, 1.4)
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  font.letterSpacing: 1
                  elide: Text.ElideRight
                  width: Math.min(implicitWidth, cityEditHitWidth)
                  anchors.verticalCenter: parent.verticalCenter
                  readonly property real cityEditHitWidth: Math.max(40, cityMetaParentWidth - Style.space(22))
                  readonly property real cityMetaParentWidth: cityMetaRow.parent ? cityMetaRow.parent.width : Style.space(200)
                }
              }

              MouseArea {
                id: cityEditMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.searchingCity = !root.searchingCity
                  if (root.searchingCity) citySearchField.forceActiveFocus()
                  else {
                    root.searchDraft = ""
                    root.searchResults = []
                  }
                }
              }
            }

            PanelActionButton {
              iconText: root.effectiveAudioPlaying ? "󰓛" : "󰐊"
              tooltipText: MathLib.neutralizeMarkup(root.effectiveAudioPlaying ? strings.t("panel.stopAudio") : strings.t("panel.testAudio"))
              foreground: root.effectiveAudioPlaying ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.25)
              hoverColor: Commons.Color.accent
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: {
                if (root.effectiveAudioPlaying) root.stopAudio()
                else root.playAdzanAudio(root.audioStyle)
              }
            }

            PanelActionButton {
              iconText: "󰑐"
              tooltipText: MathLib.neutralizeMarkup(strings.t("panel.refreshCity"))
              foreground: Qt.darker(Commons.Color.popups.text, 1.25)
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              enabled: !root.detectingLocation
              onClicked: root.detectCity(true)
            }

            PanelActionButton {
              iconText: "󰘮"
              tooltipText: MathLib.neutralizeMarkup(strings.t("panel.settingsHeader"))
              foreground: root.settingsExpanded ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.25)
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.settingsExpanded = !root.settingsExpanded
            }
          }

          // Headline next prayer & countdown cleanly on canvas
          RowLayout {
            visible: root.hasLocation && root.nextPrayerId !== ""
            width: parent.width
            spacing: Style.space(10)

            Column {
              Layout.fillWidth: true
              spacing: Style.space(2)

              PlainText {
                width: parent.width
                text: root.inAdzanWindow
                  ? root.prayerDisplayName(root.scheduleState.adzanWindowActive.id)
                  : (root.prayerDisplayName(root.nextPrayerId) + (root.scheduleState && root.scheduleState.nextAdzan ? ("  " + root.scheduleState.nextAdzan.timeText) : ""))
                color: Commons.Color.popups.text
                font.pixelSize: Style.font.title
                font.bold: true
                elide: Text.ElideRight
              }

              PlainText {
                width: parent.width
                readonly property string gregorianText: root.popupOpen || root.isPreviewMode
                  ? Qt.locale(Commons.I18n.formatLocale).toString(new Date(), "d MMM yyyy")
                  : ""
                text: root.hijriLabel !== "" && gregorianText !== ""
                  ? (root.hijriLabel + " · " + gregorianText)
                  : (root.hijriLabel || gregorianText)
                color: Qt.darker(Commons.Color.popups.text, 1.45)
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }
            }

            PlainText {
              text: root.inAdzanWindow
                ? strings.t("panel.nowBadge")
                : ("-" + MathLib.formatCountdownLong(root.displayRemainingSec))
              color: root.isApproaching ? Commons.Color.accent : Commons.Color.popups.text
              font.pixelSize: Style.font.title
              font.bold: true
            }
          }
        }

        // ---------- Inline City Search (weather panel style) ----------
        Column {
          visible: root.searchingCity
          width: parent.width
          spacing: Style.space(6)

          TextField {
            id: citySearchField
            width: parent.width
            verticalPadding: Style.space(5)
            trailingPadding: cityEditActions.width + Style.space(6)
            placeholderText: strings.t("panel.searchPlaceholder")
            foreground: Commons.Color.popups.text
            text: root.searchDraft
            onTextEdited: {
              root.searchDraft = text
              searchDebounce.restart()
            }

            Row {
              id: cityEditActions
              anchors.right: parent.right
              anchors.rightMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              PanelActionButton {
                visible: !root.autoDetectCity
                iconText: "󰆤"
                tooltipText: MathLib.neutralizeMarkup(strings.t("panel.useAuto"))
                foreground: Commons.Color.popups.text
                fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                onClicked: root.enableAutoDetectCity()
              }

              PanelActionButton {
                iconText: "󰅖"
                fontSize: Style.font.bodySmall
                tooltipText: MathLib.neutralizeMarkup(strings.t("panel.cancel"))
                foreground: Commons.Color.popups.text
                fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                onClicked: {
                  root.searchingCity = false
                  root.searchDraft = ""
                  root.searchResults = []
                }
              }
            }
          }

          // Quick switch to Weather panel city when IP geo drifted
          Rectangle {
            visible: root.showWeatherSuggestion && root.searchDraft.trim() === ""
            width: parent.width
            height: weatherPickText.implicitHeight + Style.space(10)
            radius: Style.cornerRadius
            color: weatherPickMouse.containsMouse ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent"

            PlainText {
              id: weatherPickText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("panel.useWeatherCity").arg(root.weatherLocation.name)
              color: Commons.Color.accent
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }

            MouseArea {
              id: weatherPickMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.selectCity(root.weatherLocation)
            }
          }

          PlainText {
            visible: root.searchInFlight
            text: strings.t("panel.searching")
            color: Qt.darker(Commons.Color.popups.text, 1.45)
            font.pixelSize: Style.font.caption
          }

          PlainText {
            visible: !root.searchInFlight && root.searchDraft.trim().length >= 2 && root.searchResults.length === 0 && root.searchActiveQuery !== ""
            text: strings.t("panel.noResults")
            color: Qt.darker(Commons.Color.popups.text, 1.45)
            font.pixelSize: Style.font.caption
          }

          Column {
            visible: root.searchResults.length > 0
            width: parent.width
            spacing: 0

            Repeater {
              model: root.searchResults

              Rectangle {
                required property var modelData
                width: parent.width
                height: resRowText.implicitHeight + Style.space(10)
                radius: Style.cornerRadius
                color: resMouse.containsMouse ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent"

                PlainText {
                  id: resRowText
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  text: modelData.description !== "" ? (modelData.name + " · " + modelData.description) : modelData.name
                  color: Commons.Color.popups.text
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                MouseArea {
                  id: resMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.selectCity(modelData)
                }
              }
            }
          }
        }

        // ---------- Hairline Divider ----------
        Rectangle {
          width: parent.width
          height: Style.spacing.hairline
          color: Commons.Color.popups.text
          opacity: 0.12
        }

        // ---------- Flush Borderless Schedule ----------
        Column {
          visible: root.scheduleState && root.scheduleState.entries && root.scheduleState.entries.length > 0
          width: parent.width
          spacing: Style.space(2)

          Repeater {
            model: root.scheduleState ? root.scheduleState.entries : []

            Rectangle {
              required property var modelData
              readonly property bool isNextRow: root.scheduleState && root.scheduleState.nextAdzan && !root.scheduleState.nextAdzan.isTomorrow && root.scheduleState.nextAdzan.id === modelData.id
              readonly property bool isWindowRow: root.scheduleState && root.scheduleState.adzanWindowActive && root.scheduleState.adzanWindowActive.id === modelData.id
              readonly property bool highlighted: isNextRow || isWindowRow

              width: parent.width
              height: schedRow.implicitHeight + Style.space(6)
              radius: Style.cornerRadius
              color: highlighted
                ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.10)
                : "transparent"

              RowLayout {
                id: schedRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: Style.space(6)
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(8)

                Rectangle {
                  width: Style.space(5)
                  height: Style.space(5)
                  radius: width / 2
                  color: highlighted ? Commons.Color.accent : "transparent"
                }

                PlainText {
                  Layout.fillWidth: true
                  text: root.prayerDisplayName(modelData.id)
                  color: highlighted
                    ? Commons.Color.accent
                    : (modelData.isAdzan ? Commons.Color.popups.text : Qt.darker(Commons.Color.popups.text, 1.55))
                  font.pixelSize: Style.font.bodySmall
                  font.bold: highlighted
                }

                PlainText {
                  text: modelData.timeText
                  color: highlighted
                    ? Commons.Color.accent
                    : (modelData.isAdzan ? Commons.Color.popups.text : Qt.darker(Commons.Color.popups.text, 1.55))
                  font.pixelSize: Style.font.bodySmall
                  font.bold: highlighted || modelData.isAdzan
                }
              }
            }
          }
        }

        // ---------- Preferences Drawer (borderless rows) ----------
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
            labelText: strings.t("panel.showCountdown")
            checked: root.showCountdown
            onToggled: root.updateSettings({ showCountdown: !root.showCountdown })
          }

          PrefToggleRow {
            labelText: strings.t("panel.autoDetectCity")
            checked: root.autoDetectCity
            onToggled: {
              if (root.autoDetectCity) root.updateSettings({ autoDetectCity: false })
              else root.enableAutoDetectCity()
            }
          }

          PrefToggleRow {
            labelText: strings.t("panel.playAdzanAudio")
            checked: root.audioEnabled
            onToggled: root.updateSettings({ audioEnabled: !root.audioEnabled })
          }

          PrefToggleRow {
            visible: root.audioEnabled
            labelText: strings.t("panel.respectDnd")
            checked: root.respectDnd
            onToggled: root.updateSettings({ respectDnd: !root.respectDnd })
          }

          PrefValueRow {
            visible: root.audioEnabled
            labelText: strings.t("panel.audioLength")
            valueText: root.audioStyle === "short" ? strings.t("panel.audioShort") : strings.t("panel.audioFull")
            onActivated: root.updateSettings({ audioStyle: root.audioStyle === "short" ? "full" : "short" })
          }

          PrefValueRow {
            labelText: strings.t("panel.method")
            valueText: MathLib.methodMeta(root.methodId).name
            onActivated: root.cycleMethod()
          }

          PrefValueRow {
            labelText: strings.t("panel.preReminder")
            valueText: root.preReminderMinutes > 0
              ? strings.t("panel.preMinutes").arg(Commons.I18n.formatNumber(root.preReminderMinutes))
              : strings.t("panel.preOff")
            onActivated: root.cycleSetting("preReminderMinutes", [0, 5, 10, 15], root.preReminderMinutes)
          }

          PrefToggleRow {
            labelText: strings.t("panel.prayerLock")
            checked: root.prayerLockEnabled
            onToggled: root.updateSettings({ prayerLockEnabled: !root.prayerLockEnabled })
          }

          PrefValueRow {
            visible: root.prayerLockEnabled
            labelText: strings.t("panel.preLockWindow")
            valueText: root.preLockMinutes > 0
              ? strings.t("panel.minutesShort").arg(Commons.I18n.formatNumber(root.preLockMinutes))
              : strings.t("panel.preOff")
            onActivated: root.cycleSetting("preLockMinutes", [0, 2, 5, 10], root.preLockMinutes)
          }

          PrefValueRow {
            visible: root.prayerLockEnabled
            labelText: strings.t("panel.minPrayerWait")
            valueText: strings.t("panel.minutesShort").arg(Commons.I18n.formatNumber(root.minPrayerMinutes))
            onActivated: root.cycleSetting("minPrayerMinutes", [3, 5, 7, 10], root.minPrayerMinutes)
          }

          PrefToggleRow {
            visible: root.prayerLockEnabled
            labelText: strings.t("panel.pauseMedia")
            checked: root.pauseMediaOnLock
            onToggled: root.updateSettings({ pauseMediaOnLock: !root.pauseMediaOnLock })
          }

          PrefToggleRow {
            visible: root.prayerLockEnabled && root.pauseMediaOnLock
            labelText: strings.t("panel.resumeMedia")
            checked: root.resumeMediaAfterLock
            onToggled: root.updateSettings({ resumeMediaAfterLock: !root.resumeMediaAfterLock })
          }

          Rectangle {
            width: parent.width
            height: previewLockTxt.implicitHeight + Style.space(8)
            radius: Style.cornerRadius
            color: previewLockMouse.containsMouse ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent"

            PlainText {
              id: previewLockTxt
              anchors.left: parent.left
              anchors.leftMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              text: "󰌾  " + strings.t("panel.testLock")
              color: previewLockMouse.containsMouse ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.3)
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            MouseArea {
              id: previewLockMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.testLock()
            }
          }
        }
      }
    }
  }
}
