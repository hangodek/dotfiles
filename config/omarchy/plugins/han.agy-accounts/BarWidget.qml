import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "han.agy-accounts"

  // Optional preview properties for `omarchy agent look plugin --set ...`.
  property string previewLabel: ""
  property string previewTier: ""
  property int previewLowQuota: -1

  property bool popupOpen: false
  property var accountList: []
  property string activeEmail: ""
  property int runningSessionCount: 0
  property bool keyringAvailable: true
  property bool busy: false
  property bool refreshingQuota: false
  property bool activeJobSilent: false
  property string statusBanner: ""
  property string errorBanner: ""
  property string editingEmail: ""
  property string editingDraft: ""
  property string confirmRemoveEmail: ""
  property var helperQueue: []
  property bool loadedOnce: false
  property bool startupLoadStarted: false
  property double lastHelperExitMs: 0
  property double nowMs: Date.now()

  readonly property bool showLabel: setting("showLabel", false) === true
  readonly property bool autoResumeSessions: setting("autoResumeSessions", true) === true
  readonly property bool autoSwitch: setting("autoSwitch", false) === true
  readonly property bool syncRemoteControl: setting("syncRemoteControl", true) === true
  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("agy_accounts.py")).replace(/^file:\/\//, ""))
  readonly property string stateFilePath: {
    var base = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    return base + "/han.agy-accounts/accounts.json"
  }

  readonly property var activeAccount: {
    for (var i = 0; i < accountList.length; i++) {
      if (accountList[i].active) return accountList[i]
    }
    return null
  }

  readonly property string displayLabel: {
    if (previewLabel !== "") return previewLabel
    return activeAccount ? activeAccount.label : ""
  }

  readonly property string displayTier: {
    if (previewTier !== "") return previewTier
    return activeAccount ? activeAccount.tier : ""
  }

  readonly property var lowestQuota: {
    if (previewLowQuota >= 0) return previewLowQuota
    return Model.minQuotaPct(activeAccount, root.nowMs)
  }

  readonly property bool isLowQuota: lowestQuota !== null && lowestQuota <= 15
  readonly property bool hasActive: displayLabel !== ""

  readonly property string barLabelText: {
    if ((root.bar && root.bar.vertical) || (!root.showLabel && root.previewLabel === "")) return "󰀙"
    var shortName = root.hasActive ? Model.shortenLabel(root.displayLabel, 14) : strings.t("widget.signedOut")
    return "󰀙 " + shortName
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

  function close() {
    popupOpen = false
    editingEmail = ""
    editingDraft = ""
    confirmRemoveEmail = ""
  }

  function togglePopup() {
    if (popupOpen) {
      close()
    } else {
      editingEmail = ""
      editingDraft = ""
      confirmRemoveEmail = ""
      errorBanner = ""
      nowMs = Date.now()
      popupOpen = true
      runStatus(false, true)
    }
  }

  function buildTooltip() {
    var head = ""
    if (root.hasActive) {
      head = root.displayTier !== ""
        ? strings.t("widget.tooltipActive").arg(root.displayLabel).arg(root.displayTier)
        : strings.t("widget.tooltipActiveNoTier").arg(root.displayLabel)
      var q = Model.formatQuotaLine(root.activeAccount, strings.t, Commons.I18n.formatNumber, root.nowMs)
      if (q !== "") head += " (" + q + ")"
    } else {
      head = strings.t("widget.tooltipSignedOut")
    }
    return Model.neutralizeMarkup(head + " — " + strings.t("widget.tooltipHint"))
  }

  function runHelper(argv, bannerText, isRefresh, silent) {
    var isSilent = !!silent
    if (helperProc.running) {
      if (isSilent) return
      // Explicit actions all wait their turn; only the newest status refresh is kept, after them.
      var isStatus = argv[0] === "status"
      var actions = root.helperQueue.filter(function(job) { return job.argv[0] !== "status" })
      var statuses = root.helperQueue.filter(function(job) { return job.argv[0] === "status" })
      var job = { argv: argv, banner: bannerText || "", isRefresh: !!isRefresh, silent: false }
      root.helperQueue = isStatus ? actions.concat([job]) : actions.concat([job], statuses)
      return
    }
    root.activeJobSilent = isSilent
    if (!isSilent) {
      root.busy = true
      root.refreshingQuota = !!isRefresh
      root.errorBanner = ""
      root.statusBanner = bannerText || ""
    }
    helperProc.stdoutBuffer = ""
    helperProc.command = ["python3", "-S", root.helperPath].concat(argv)
    helperProc.running = true
  }

  function autoCheckArgs(refreshActive) {
    var argv = ["auto-check", "--notify"]
    if (refreshActive) argv.push("--refresh-active")
    if (root.autoResumeSessions) {
      argv.push("--auto-resume", "--defer-worker")
    } else {
      argv.push("--no-auto-resume")
    }
    argv.push(root.syncRemoteControl ? "--sync-rc" : "--no-sync-rc")
    return argv
  }

  function runAutoCheck(refreshActive) {
    if (helperProc.running || root.busy) return
    runHelper(autoCheckArgs(refreshActive), "", false, true)
  }

  function runStatus(refreshQuota, withSessions) {
    var argv = ["status"]
    if (refreshQuota) argv.push("--refresh")
    if (withSessions) argv.push("--with-sessions")
    var banner = refreshQuota ? strings.t("panel.refreshingStatus") : ""
    runHelper(argv, banner, refreshQuota)
  }

  function startInitialLoad() {
    if (root.startupLoadStarted || root.previewLabel !== "") return
    root.startupLoadStarted = true
    root.runStatus(false, false)
  }

  function switchAccount(target, notify) {
    var label = target
    for (var i = 0; i < accountList.length; i++) {
      if (accountList[i].email === target) {
        label = accountList[i].label
        break
      }
    }
    var argv = ["switch", target]
    if (notify) argv.push("--notify")
    if (root.autoResumeSessions) {
      argv.push("--auto-resume", "--defer-worker")
    } else {
      argv.push("--no-auto-resume")
    }
    argv.push(root.syncRemoteControl ? "--sync-rc" : "--no-sync-rc")
    var msg = target === "next" ? "" : strings.t("panel.switchingStatus").arg(label)
    confirmRemoveEmail = ""
    editingEmail = ""
    runHelper(argv, msg, false)
    if (target === "next" ? root.accountList.length > 1 : target !== root.activeEmail) {
      postSwitchRefreshTimer.restart()
    }
  }

  function toggleSetting(settingKey, nextValue) {
    var entry = { id: root.moduleName }
    for (var key in root.settings) {
      if (key !== "id") entry[key] = root.settings[key]
    }
    entry[settingKey] = nextValue
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, entry)
    }
  }

  function saveLabel(email, draft) {
    editingEmail = ""
    editingDraft = ""
    runHelper(["rename", email, draft], "", false)
  }

  function removeAccount(email) {
    confirmRemoveEmail = ""
    editingEmail = ""
    runHelper(["remove", email], "", false)
  }

  function launchLoginFlow(reauthEmail) {
    close()
    statusBanner = strings.t("panel.addingStatus")
    var argv = [
      "xdg-terminal-exec",
      "--app-id=org.omarchy.terminal",
      "--title=Antigravity",
      "--",
      "python3",
      "-S",
      root.helperPath
    ]
    if (reauthEmail && reauthEmail !== "") {
      argv.push("reauth-flow", reauthEmail)
    } else {
      argv.push("add-flow")
    }
    Util.execArgv(argv)
  }

  function applyResponse(rawText, silent) {
    var data = Model.normalizePayload(rawText)
    root.keyringAvailable = data.keyringAvailable
    if (!(silent && !data.autoSwitched && (root.editingEmail !== "" || root.confirmRemoveEmail !== ""))) {
      root.activeEmail = data.activeEmail
      root.runningSessionCount = data.runningSessionCount
      root.accountList = data.accounts
    }
    root.loadedOnce = true
    root.nowMs = Date.now()

    if (!data.keyringAvailable) {
      root.errorBanner = strings.t("panel.keyringUnavailable")
    } else if (!data.ok && data.error !== "") {
      root.errorBanner = data.error
    } else if (!silent) {
      root.errorBanner = ""
    }

    if (data.autoSwitched) {
      postSwitchRefreshTimer.restart()
    }

    if (data.pendingRestart) {
      Util.execArgv(["python3", "-S", root.helperPath, "restart-worker", "--pending-file"])
    }
  }

  Process {
    id: helperProc
    property string stdoutBuffer: ""
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(chunk) {
        helperProc.stdoutBuffer += chunk
      }
    }
    onExited: function(exitCode) {
      var wasSilent = root.activeJobSilent
      root.activeJobSilent = false
      if (!wasSilent) {
        root.busy = false
        root.refreshingQuota = false
        root.statusBanner = ""
      }
      root.lastHelperExitMs = Date.now()
      if (helperProc.stdoutBuffer.trim() !== "") {
        root.applyResponse(helperProc.stdoutBuffer, wasSilent)
      } else if (exitCode !== 0 && root.errorBanner === "") {
        root.errorBanner = strings.t("panel.keyringUnavailable")
      }
      if (root.helperQueue.length > 0) {
        var next = root.helperQueue[0]
        root.helperQueue = root.helperQueue.slice(1)
        root.runHelper(next.argv, next.banner, next.isRefresh, next.silent)
      }
    }
  }

  WatchedFile {
    id: stateWatcher
    path: root.stateFilePath
    onTextChanged: {
      if (!root.loadedOnce || helperProc.running) return
      var elapsed = Date.now() - root.lastHelperExitMs
      if (elapsed >= 0 && elapsed < 1500) return
      root.runStatus(false, root.popupOpen)
    }
  }

  Timer {
    id: postSwitchRefreshTimer
    interval: 6000
    repeat: false
    onTriggered: root.runStatus(false, root.popupOpen)
  }

  Timer {
    id: autoSwitchLogTimer
    interval: 15000
    repeat: true
    running: root.autoSwitch && root.loadedOnce && root.keyringAvailable && root.previewLabel === "" && root.accountList.length >= 2
    onTriggered: root.runAutoCheck(false)
  }

  Timer {
    id: autoSwitchQuotaTimer
    interval: 120000
    repeat: true
    running: root.autoSwitch && root.loadedOnce && root.keyringAvailable && root.previewLabel === "" && root.accountList.length >= 2
    onTriggered: root.runAutoCheck(true)
  }

  ShellIpc {
    target: "han.agy-accounts"
    function refresh(): void { root.runStatus(true, root.popupOpen) }
    function next(): void { root.switchAccount("next", true) }
    function open(): void {
      if (!root.popupOpen) root.togglePopup()
    }
    function close(): void { root.close() }
    function toggle(): void { root.togglePopup() }
  }

  onBarChanged: if (root.bar) root.startInitialLoad()
  Component.onCompleted: root.startInitialLoad()

  Connections {
    target: root.bar
    function onSessionLockedChanged() {
      if (root.bar && root.bar.sessionLocked && root.popupOpen) root.close()
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barLabelText
    centerFigures: false
    active: root.isLowQuota
    dimmed: !root.hasActive
    tooltipText: root.buildTooltip()
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton || mouseButton === Qt.MiddleButton) {
        if (root.accountList.length >= 2) {
          root.switchAccount("next", true)
        } else {
          root.togglePopup()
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
    contentWidth: popup.fittedContentWidth(Style.space(340))
    contentHeight: popup.fittedContentHeight(cardColumn.implicitHeight, Style.space(520))

    Column {
      id: cardColumn
      width: parent.width
      spacing: Style.space(8)

      // ---------- Header ----------
      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        Image {
          Layout.preferredWidth: Style.space(20)
          Layout.preferredHeight: Style.space(20)
          sourceSize: Qt.size(Style.space(40), Style.space(40))
          fillMode: Image.PreserveAspectFit
          smooth: true
          source: Util.luminance(Commons.Color.popups.background) >= 0.5
            ? Qt.resolvedUrl("assets/agy-light.svg")
            : Qt.resolvedUrl("assets/agy.svg")
        }

        Column {
          Layout.fillWidth: true
          spacing: Style.space(1)

          PlainText {
            text: strings.t("panel.title")
            color: Commons.Color.popups.text
            font.pixelSize: Style.font.subtitle
            font.bold: true
            elide: Text.ElideRight
            width: parent.width
          }

          PlainText {
            text: root.accountList.length > 0
              ? strings.tn("panel.accountsCount", root.accountList.length).arg(Commons.I18n.formatNumber(root.accountList.length))
              : strings.t("panel.noAccounts")
            color: Qt.darker(Commons.Color.popups.text, 1.45)
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
            width: parent.width
          }
        }

        PanelActionButton {
          iconText: "󰑐"
          tooltipText: Model.neutralizeMarkup(strings.t("panel.refreshTooltip"))
          foreground: Qt.darker(Commons.Color.popups.text, 1.25)
          fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
          enabled: !root.busy && root.accountList.length > 0
          onClicked: root.runStatus(true, true)
        }

        PanelActionButton {
          iconText: "󰀔"
          tooltipText: Model.neutralizeMarkup(strings.t("panel.addTooltip"))
          foreground: Qt.darker(Commons.Color.popups.text, 1.25)
          fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
          enabled: !root.busy && root.keyringAvailable
          onClicked: root.launchLoginFlow("")
        }
      }

      PanelSeparator {
        width: parent.width
        foreground: Commons.Color.popups.text
      }

      // ---------- Status / Error Banner ----------
      PlainText {
        visible: root.errorBanner !== "" || root.statusBanner !== ""
        width: parent.width
        wrapMode: Text.WordWrap
        text: root.errorBanner !== "" ? root.errorBanner : root.statusBanner
        color: root.errorBanner !== "" ? Commons.Color.urgent : Qt.darker(Commons.Color.popups.text, 1.35)
        font.pixelSize: Style.font.caption
      }

      // ---------- Empty State ----------
      Column {
        visible: root.accountList.length === 0 && !root.busy && root.keyringAvailable
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          width: parent.width
          text: strings.t("panel.emptyTitle")
          color: Commons.Color.popups.text
          font.pixelSize: Style.font.body
          font.bold: true
          wrapMode: Text.WordWrap
        }

        PlainText {
          width: parent.width
          text: strings.t("panel.emptyBody")
          color: Qt.darker(Commons.Color.popups.text, 1.45)
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Button {
          width: parent.width
          iconText: "󰀔"
          text: strings.t("panel.signInButton")
          foreground: Commons.Color.popups.text
          onClicked: root.launchLoginFlow("")
        }
      }

      // ---------- Saved Accounts List ----------
      Flickable {
        id: accountsScroll
        visible: root.accountList.length > 0
        width: parent.width
        height: Math.min(accountsColumn.implicitHeight, Style.space(320))
        contentWidth: width
        contentHeight: accountsColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        SmoothWheel { flickable: accountsScroll }

        Column {
          id: accountsColumn
          width: parent.width
          spacing: Style.space(2)

          Repeater {
            model: root.accountList

            delegate: Rectangle {
              id: rowCard
              required property var modelData
              readonly property bool isEditing: root.editingEmail === modelData.email
              readonly property bool isConfirmRemove: root.confirmRemoveEmail === modelData.email
              readonly property var rowMinQuota: Model.minQuotaPct(modelData, root.nowMs)
              readonly property bool rowLowQuota: rowMinQuota !== null && rowMinQuota <= 15
              readonly property bool rowQuotaStale: Model.isQuotaStale(modelData.quotaFetchedAtMs, root.nowMs)
              readonly property string quotaText: Model.formatQuotaLine(modelData, strings.t, Commons.I18n.formatNumber, root.nowMs)
              readonly property string quotaAge: Model.formatQuotaAge(modelData.quotaFetchedAtMs, root.nowMs, strings.t, Commons.I18n.formatNumber)
              readonly property string quotaDisplayText: {
                if (quotaText === "") return ""
                if (quotaAge === "" || quotaText === strings.t("panel.quotaResetPending")) return quotaText
                return quotaText + strings.t("panel.quotaSeparator") + quotaAge
              }

              width: accountsColumn.width
              implicitHeight: rowLayout.implicitHeight + Style.space(10)
              radius: Style.cornerRadius
              color: rowMouse.containsMouse
                ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent)
                : (modelData.active
                    ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.08)
                    : "transparent")

              Behavior on color { ColorAnimation { duration: Style.duration(80) } }

              MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: !rowCard.isEditing && !modelData.active && !root.busy
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: root.switchAccount(modelData.email, true)
              }

              RowLayout {
                id: rowLayout
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Style.space(6)
                spacing: Style.space(8)

                Item {
                  Layout.alignment: Qt.AlignTop
                  Layout.topMargin: Style.space(2)
                  width: Style.space(14)
                  height: Style.space(14)

                  PlainText {
                    anchors.centerIn: parent
                    visible: modelData.active
                    text: "󰄬"
                    color: Commons.Color.accent
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }
                }

                Column {
                  Layout.fillWidth: true
                  spacing: Style.space(3)

                  // Normal display mode
                  Column {
                    visible: !rowCard.isEditing
                    width: parent.width
                    spacing: Style.space(2)

                    RowLayout {
                      width: parent.width
                      spacing: Style.space(6)

                      PlainText {
                        Layout.fillWidth: true
                        text: modelData.label
                        color: modelData.active ? Commons.Color.accent : Commons.Color.popups.text
                        font.pixelSize: Style.font.body
                        font.bold: modelData.active
                        elide: Text.ElideRight
                      }

                      PlainText {
                        visible: modelData.tier !== ""
                        text: modelData.tier
                        color: Qt.darker(Commons.Color.popups.text, 1.45)
                        font.pixelSize: Style.font.caption
                      }
                    }

                    PlainText {
                      width: parent.width
                      text: modelData.email
                      color: Qt.darker(Commons.Color.popups.text, 1.45)
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }

                    PlainText {
                      visible: rowCard.quotaDisplayText !== ""
                      width: parent.width
                      text: rowCard.quotaDisplayText
                      color: rowCard.rowLowQuota ? Commons.Color.urgent : Qt.darker(Commons.Color.popups.text, 1.35)
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }

                    Rectangle {
                      visible: rowCard.rowMinQuota !== null
                      width: parent.width
                      height: Style.space(2)
                      radius: height / 2
                      color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)

                      Rectangle {
                        height: parent.height
                        radius: parent.radius
                        width: Math.max(height, parent.width * ((rowCard.rowMinQuota || 0) / 100.0))
                        color: rowCard.rowLowQuota ? Commons.Color.urgent : Commons.Color.accent
                        Behavior on width { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
                      }
                    }
                  }

                  // Inline rename mode
                  RowLayout {
                    visible: rowCard.isEditing
                    width: parent.width
                    spacing: Style.space(4)

                    TextField {
                      id: renameField
                      Layout.fillWidth: true
                      verticalPadding: Style.space(3)
                      foreground: Commons.Color.popups.text
                      placeholderText: strings.t("panel.labelPlaceholder")
                      text: rowCard.isEditing ? root.editingDraft : ""
                      maximumLength: 40
                      onTextEdited: root.editingDraft = text
                      onAccepted: root.saveLabel(modelData.email, text)
                      Keys.onEscapePressed: {
                        root.editingEmail = ""
                        root.editingDraft = ""
                      }
                    }

                    PanelActionButton {
                      iconText: "󰄬"
                      tooltipText: Model.neutralizeMarkup(strings.t("panel.saveTooltip"))
                      foreground: Commons.Color.accent
                      fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                      onClicked: root.saveLabel(modelData.email, renameField.text)
                    }

                    PanelActionButton {
                      iconText: "󰅖"
                      tooltipText: Model.neutralizeMarkup(strings.t("panel.cancelTooltip"))
                      foreground: Commons.Color.popups.text
                      fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                      onClicked: {
                        root.editingEmail = ""
                        root.editingDraft = ""
                      }
                    }
                  }
                }

                // Row action buttons
                Row {
                  visible: !rowCard.isEditing
                  Layout.alignment: Qt.AlignTop
                  spacing: Style.space(2)
                  opacity: rowMouse.containsMouse || rowCard.isConfirmRemove ? 0.95 : 0.35
                  Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }

                  PanelActionButton {
                    iconText: "󰲶"
                    tooltipText: Model.neutralizeMarkup(strings.t("panel.renameTooltip"))
                    foreground: Commons.Color.popups.text
                    fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                    enabled: !root.busy
                    onClicked: {
                      root.confirmRemoveEmail = ""
                      root.editingEmail = modelData.email
                      root.editingDraft = modelData.label
                    }
                  }

                  PanelActionButton {
                    iconText: "󰍂"
                    tooltipText: Model.neutralizeMarkup(strings.t("panel.reauthTooltip"))
                    foreground: Commons.Color.popups.text
                    fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                    enabled: !root.busy
                    onClicked: root.launchLoginFlow(modelData.email)
                  }

                  PanelActionButton {
                    iconText: rowCard.isConfirmRemove ? "󰅖" : "󰧧"
                    tooltipText: Model.neutralizeMarkup(rowCard.isConfirmRemove
                      ? strings.t("panel.confirmRemoveTooltip").arg(modelData.label)
                      : strings.t("panel.removeTooltip"))
                    foreground: rowCard.isConfirmRemove ? Commons.Color.urgent : Commons.Color.popups.text
                    hoverColor: Commons.Color.urgent
                    outlined: rowCard.isConfirmRemove
                    fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
                    enabled: !root.busy
                    onClicked: {
                      if (rowCard.isConfirmRemove) {
                        root.removeAccount(modelData.email)
                      } else {
                        root.confirmRemoveEmail = modelData.email
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }

      PanelSeparator {
        visible: root.accountList.length > 0
        width: parent.width
        foreground: Commons.Color.popups.text
      }

      // ---------- Toggles & Footer ----------
      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          Layout.fillWidth: true
          text: strings.t("panel.showLabel")
          color: Commons.Color.popups.text
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }

        ToggleSwitch {
          checked: root.showLabel
          foreground: Commons.Color.popups.text
          trackHeight: Style.space(16)
          onToggled: root.toggleSetting("showLabel", !root.showLabel)
        }
      }

      RowLayout {
        visible: root.accountList.length > 0
        width: parent.width
        spacing: Style.space(8)

        Column {
          Layout.fillWidth: true
          spacing: Style.space(1)

          PlainText {
            width: parent.width
            text: strings.t("panel.autoResumeLabel")
            color: Commons.Color.popups.text
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          PlainText {
            visible: root.autoResumeSessions && root.runningSessionCount > 0
            width: parent.width
            text: strings.tn("panel.autoResumeHint", root.runningSessionCount).arg(Commons.I18n.formatNumber(root.runningSessionCount))
            color: Qt.darker(Commons.Color.popups.text, 1.45)
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        ToggleSwitch {
          checked: root.autoResumeSessions
          foreground: Commons.Color.popups.text
          trackHeight: Style.space(16)
          onToggled: root.toggleSetting("autoResumeSessions", !root.autoResumeSessions)
        }
      }

      RowLayout {
        visible: root.accountList.length > 0
        width: parent.width
        spacing: Style.space(8)

        Column {
          Layout.fillWidth: true
          spacing: Style.space(1)

          PlainText {
            width: parent.width
            text: strings.t("panel.autoSwitchLabel")
            color: Commons.Color.popups.text
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          PlainText {
            visible: root.autoSwitch
            width: parent.width
            text: strings.t("panel.autoSwitchHint")
            color: Qt.darker(Commons.Color.popups.text, 1.45)
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        ToggleSwitch {
          checked: root.autoSwitch
          foreground: Commons.Color.popups.text
          trackHeight: Style.space(16)
          onToggled: root.toggleSetting("autoSwitch", !root.autoSwitch)
        }
      }

      RowLayout {
        visible: root.accountList.length > 0
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          Layout.fillWidth: true
          text: strings.t("panel.syncRemoteControlLabel")
          color: Commons.Color.popups.text
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }

        ToggleSwitch {
          checked: root.syncRemoteControl
          foreground: Commons.Color.popups.text
          trackHeight: Style.space(16)
          onToggled: root.toggleSetting("syncRemoteControl", !root.syncRemoteControl)
        }
      }
    }
  }
}
