import QtQuick
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "han.fullwidth"

  property bool isFullWidth: false

  visible: isFullWidth
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function updateState() {
    if (!root.bar) return
    if (!probeProcess.running) {
      probeBuffer = ""
      probeProcess.running = true
    }
  }

  property string probeBuffer: ""

  Process {
    id: probeProcess
    command: ["hyprctl", "activewindow", "-j"]
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(chunk) {
        root.probeBuffer += chunk
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      try {
        var parsed = JSON.parse(root.probeBuffer || "{}")
        var fs = Number(parsed.fullscreen || 0)
        root.isFullWidth = (fs > 0)
      } catch (e) {
        // Ignore transient empty output when no window is focused.
      }
    }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = String(event && event.name ? event.name : "")
      if (name === "fullscreen") {
        var val = parseInt(String(event.data || "0").trim(), 10)
        root.isFullWidth = (!isNaN(val) && val > 0)
      } else if (name === "activewindow" || name === "activewindowv2" || name === "focusedmon" || name === "workspace") {
        root.updateState()
      }
    }
  }

  onBarChanged: root.updateState()
  Component.onCompleted: root.updateState()

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰊓"
    centerFigures: false
    active: root.isFullWidth
    useActiveColor: false
    keepSpace: false
    tooltipText: strings.t("tooltip")
    onPressed: function() {
      if (root.bar) {
        root.bar.run('hyprctl dispatch "hl.dsp.window.fullscreen({ mode = \\"maximized\\" })"')
      }
    }
  }
}
