import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "PrayerMath.js" as MathLib

Item {
  id: overlayRoot

  property bool active: false
  property bool isPreview: false
  property bool adzanArrived: false
  property bool audioPlaying: false
  property bool canConfirm: false
  property string prayerName: ""
  property string prayerTimeText: ""
  property string cityName: ""
  property int preRemainingSec: 0
  property int unlockRemainingSec: 0
  property double currentTimeMs: Date.now()
  property var hadith: ({})
  property var strings: null
  property string fontFamily: Style.font.family

  signal confirmCompleted()
  signal emergencyDismissed()
  signal stopAudioRequested()

  function t(key) {
    return overlayRoot.strings ? overlayRoot.strings.t(key) : key
  }

  readonly property string eyebrowText: {
    var upper = (overlayRoot.prayerName || "").toUpperCase()
    var base = overlayRoot.adzanArrived
      ? overlayRoot.t("lock.prayerEyebrow").arg(upper).arg(overlayRoot.prayerTimeText)
      : overlayRoot.t("lock.approachingEyebrow").arg(upper).arg(overlayRoot.prayerTimeText)
    if (overlayRoot.isPreview) return base + " · " + overlayRoot.t("lock.previewBadge")
    return base
  }

  readonly property string heroTimeText: {
    if (!overlayRoot.adzanArrived) return "-" + MathLib.formatMmSs(overlayRoot.preRemainingSec)
    if (!overlayRoot.canConfirm && overlayRoot.unlockRemainingSec > 0) return MathLib.formatMmSs(overlayRoot.unlockRemainingSec)
    var ts = overlayRoot.currentTimeMs > 0 ? overlayRoot.currentTimeMs : Date.now()
    return Qt.locale(Commons.I18n.formatLocale).toString(new Date(ts), "HH:mm")
  }

  readonly property string statusLine: {
    if (!overlayRoot.adzanArrived) return overlayRoot.t("lock.preStatus")
    if (!overlayRoot.canConfirm) return overlayRoot.t("lock.waitStatus")
    return overlayRoot.t("lock.readyStatus")
  }

  readonly property string primaryButtonLabel: {
    if (overlayRoot.canConfirm) return overlayRoot.t("lock.btnConfirm")
    if (!overlayRoot.adzanArrived) return overlayRoot.t("lock.btnWaitAdzan").arg(MathLib.formatMmSs(overlayRoot.preRemainingSec))
    if (overlayRoot.unlockRemainingSec > 0) return overlayRoot.t("lock.btnWaitPrayer").arg(MathLib.formatMmSs(overlayRoot.unlockRemainingSec))
    if (overlayRoot.audioPlaying) return overlayRoot.t("lock.btnWaitAudio")
    return overlayRoot.t("lock.btnWaitPrayer").arg("00:00")
  }

  readonly property string translationText: {
    var h = overlayRoot.hadith
    if (!h) return ""
    var loc = String(Commons.I18n.formatLocale || "").toLowerCase()
    return loc.indexOf("id") === 0 ? (h.idText || h.enText || "") : (h.enText || h.idText || "")
  }

  Variants {
    model: overlayRoot.active ? Quickshell.screens : []

    PanelWindow {
      id: win
      required property var modelData

      screen: modelData
      visible: overlayRoot.active && !!modelData
      anchors { top: true; left: true; bottom: true; right: true }
      color: "transparent"
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.namespace: "han-adzan-overlay"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

      ShortcutInhibitor {
        window: win
        enabled: win.visible && (!Hyprland.focusedMonitor || (win.screen && win.screen.name === Hyprland.focusedMonitor.name))
      }

      FocusScope {
        id: focusScope
        anchors.fill: parent
        focus: true

        onVisibleChanged: if (visible) Qt.callLater(function () { focusScope.forceActiveFocus() })

        Connections {
          target: Quickshell
          function onScreensChanged() {
            if (win.visible) Qt.callLater(function () { focusScope.forceActiveFocus() })
          }
        }

        // Absorb keyboard presses so accidental shortcuts or typing stay locked out,
        // keeping explicit mouse confirmation as the intentional gesture.
        Keys.onPressed: function (event) {
          event.accepted = true
        }

        // Translucent backdrop over Hyprland's real-time compositor blur
        Rectangle {
          anchors.fill: parent
          color: Commons.Color.background
          opacity: 0.72
        }

        ColumnLayout {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(64), Style.space(680))
          spacing: Style.space(18)

          // Eyebrow & city context
          RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(8)

            Item { Layout.fillWidth: true }

            Text {
              textFormat: Text.PlainText
              text: overlayRoot.eyebrowText + (overlayRoot.cityName !== "" ? (" · " + overlayRoot.cityName.toUpperCase()) : "")
              color: Commons.Color.accent
              font.family: overlayRoot.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.4
            }

            Item { Layout.fillWidth: true }
          }

          // Hero timer / clock display (Omarchy LockView aesthetic)
          Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: overlayRoot.heroTimeText
            color: Commons.Color.foreground
            font.family: overlayRoot.fontFamily
            font.pixelSize: Math.max(54, Style.space(68))
            font.bold: true
            font.letterSpacing: 1
          }

          Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: overlayRoot.statusLine
            color: Qt.darker(Commons.Color.foreground, 1.35)
            font.family: overlayRoot.fontFamily
            font.pixelSize: Style.font.body
          }

          // Subtle hairline separating clock from Hadith
          Rectangle {
            Layout.alignment: Qt.AlignHCenter
            width: Math.min(parent.width, Style.space(420))
            height: Style.spacing.hairline
            color: Commons.Color.foreground
            opacity: 0.16
          }

          // Verified Hadith reminder
          ColumnLayout {
            visible: !!(overlayRoot.hadith && overlayRoot.hadith.arabic)
            Layout.fillWidth: true
            Layout.maximumWidth: Style.space(620)
            Layout.alignment: Qt.AlignHCenter
            spacing: Style.space(10)

            Text {
              Layout.fillWidth: true
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              textFormat: Text.PlainText
              text: overlayRoot.hadith ? (overlayRoot.hadith.arabic || "") : ""
              color: Commons.Color.foreground
              font.family: "Noto Naskh Arabic"
              font.pixelSize: Style.space(22)
              lineHeight: 1.5
            }

            Text {
              Layout.fillWidth: true
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              textFormat: Text.PlainText
              text: overlayRoot.translationText
              color: Qt.darker(Commons.Color.foreground, 1.25)
              font.family: overlayRoot.fontFamily
              font.pixelSize: Style.font.bodySmall
              lineHeight: 1.4
            }

            Text {
              Layout.fillWidth: true
              horizontalAlignment: Text.AlignHCenter
              textFormat: Text.PlainText
              text: overlayRoot.hadith ? (overlayRoot.hadith.source || "") : ""
              color: Qt.darker(Commons.Color.foreground, 1.65)
              font.family: overlayRoot.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // Primary prayer completion button (activates once adzan + min wait finish)
          Item {
            Layout.fillWidth: true
            implicitHeight: confirmBtn.implicitHeight + Style.space(6)

            Button {
              id: confirmBtn
              anchors.horizontalCenter: parent.horizontalCenter
              text: overlayRoot.primaryButtonLabel
              iconText: overlayRoot.canConfirm ? "󰄬" : "󰔟"
              bordered: true
              active: overlayRoot.canConfirm
              selected: overlayRoot.canConfirm
              enabled: overlayRoot.canConfirm
              fontFamily: overlayRoot.fontFamily
              fontSize: Style.font.body
              horizontalPadding: Style.space(22)
              verticalPadding: Style.space(10)
              foreground: overlayRoot.canConfirm ? Commons.Color.foreground : Qt.darker(Commons.Color.foreground, 1.55)
              opacity: overlayRoot.canConfirm ? 1.0 : 0.6
              onClicked: overlayRoot.confirmCompleted()
            }
          }

          // Always-accessible emergency dismiss + stop audio
          RowLayout {
            Layout.alignment: Qt.AlignHCenter
            spacing: Style.space(16)

            Button {
              visible: overlayRoot.audioPlaying
              text: overlayRoot.t("lock.stopAudio")
              iconText: "󰓛"
              bordered: false
              fontFamily: overlayRoot.fontFamily
              fontSize: Style.font.caption
              foreground: Qt.darker(Commons.Color.foreground, 1.35)
              onClicked: overlayRoot.stopAudioRequested()
            }

            Button {
              text: overlayRoot.t("lock.emergencyDismiss")
              bordered: false
              fontFamily: overlayRoot.fontFamily
              fontSize: Style.font.caption
              foreground: Qt.darker(Commons.Color.foreground, 1.45)
              onClicked: overlayRoot.emergencyDismissed()
            }
          }
        }
      }
    }
  }
}
