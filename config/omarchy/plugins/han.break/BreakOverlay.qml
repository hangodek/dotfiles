import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BreakLogic.js" as Logic

Item {
  id: overlayRoot

  property bool active: false
  property bool isPreview: false
  property string breakType: "micro"
  property int remainingSec: 0
  property int durationSec: 25
  property var tip: ({})
  property var strings: null
  property string fontFamily: Style.font.family

  signal emergencyDismissed()

  function t(key) {
    return overlayRoot.strings ? overlayRoot.strings.t(key) : key
  }

  readonly property real progressFraction: {
    var total = Math.max(1, overlayRoot.durationSec)
    var elapsed = Math.max(0, total - Math.max(0, overlayRoot.remainingSec))
    return Math.min(1, elapsed / total)
  }

  readonly property string eyebrowText: {
    var base = overlayRoot.breakType === "long"
      ? overlayRoot.t("overlay.longEyebrow")
      : overlayRoot.t("overlay.microEyebrow")
    if (overlayRoot.isPreview) return base + " · " + overlayRoot.t("overlay.previewBadge")
    return base
  }

  readonly property string headlineText: overlayRoot.breakType === "long"
    ? overlayRoot.t("overlay.longTitle")
    : overlayRoot.t("overlay.microTitle")

  readonly property string tipText: {
    var obj = overlayRoot.tip
    if (!obj) return ""
    var loc = String(Commons.I18n.formatLocale || "").toLowerCase()
    return loc.indexOf("id") === 0 ? (obj.idText || obj.enText || "") : (obj.enText || obj.idText || "")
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
      WlrLayershell.namespace: "han-break-overlay"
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

        Keys.onPressed: function (event) {
          event.accepted = true
        }

        // Translucent backdrop blurred smoothly by Hyprland compositor
        Rectangle {
          anchors.fill: parent
          color: Commons.Color.background
          opacity: 0.70
        }

        ColumnLayout {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(64), Style.space(560))
          spacing: Style.space(18)

          Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: overlayRoot.eyebrowText
            color: Commons.Color.accent
            font.family: overlayRoot.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 1.4
          }

          Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: Logic.formatMmSs(overlayRoot.remainingSec)
            color: Commons.Color.foreground
            font.family: overlayRoot.fontFamily
            font.pixelSize: Math.max(58, Style.space(72))
            font.bold: true
            font.letterSpacing: 1
          }

          Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: overlayRoot.headlineText
            color: Commons.Color.foreground
            font.family: overlayRoot.fontFamily
            font.pixelSize: Style.font.heading
            font.bold: true
          }

          // Thin 2px progress line matching Omarchy sliders/meters
          Rectangle {
            Layout.alignment: Qt.AlignHCenter
            width: Math.min(parent.width, Style.space(320))
            height: 2
            radius: 1
            color: Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 0.14)

            Rectangle {
              anchors.left: parent.left
              anchors.top: parent.top
              anchors.bottom: parent.bottom
              width: Math.round(parent.width * overlayRoot.progressFraction)
              radius: 1
              color: Commons.Color.accent

              Behavior on width {
                NumberAnimation { duration: 220 }
              }
            }
          }

          Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: overlayRoot.tipText
            color: Qt.darker(Commons.Color.foreground, 1.28)
            font.family: overlayRoot.fontFamily
            font.pixelSize: Style.font.body
            lineHeight: 1.4
          }

          Item {
            Layout.fillWidth: true
            implicitHeight: emergencyBtn.implicitHeight + Style.space(4)

            Button {
              id: emergencyBtn
              anchors.horizontalCenter: parent.horizontalCenter
              text: overlayRoot.t("overlay.emergencyExit")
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
