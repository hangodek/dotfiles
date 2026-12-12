import QtQuick
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "han.fullwidth"

  readonly property var activeToplevel: Hyprland.activeToplevel
  readonly property var activeIpc: activeToplevel ? activeToplevel.lastIpcObject : null
  property bool isFullWidth: false

  function syncFromToplevel() {
    var ipc = root.activeIpc
    root.isFullWidth = !!(ipc && Number(ipc.fullscreen || 0) > 0)
  }

  onActiveToplevelChanged: syncFromToplevel()
  onActiveIpcChanged: syncFromToplevel()
  onBarChanged: if (root.bar) syncFromToplevel()
  Component.onCompleted: syncFromToplevel()

  visible: isFullWidth
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = String(event && event.name ? event.name : "")
      if (name === "fullscreen") {
        var val = parseInt(String(event.data || "0").trim(), 10)
        root.isFullWidth = (!isNaN(val) && val > 0)
      } else if (name === "focusedmon" || name === "workspace") {
        Hyprland.refreshToplevels()
      }
    }
  }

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
