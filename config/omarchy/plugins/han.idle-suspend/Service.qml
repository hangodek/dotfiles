import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import Quickshell.Wayland
import qs.Commons
import "IdleSuspendLogic.js" as Logic

Item {
  id: root

  property var shell: null
  property var manifest: null
  property var barWidgetRegistry: null
  property var pluginRegistry: null

  readonly property string home: Quickshell.env("HOME")
  readonly property var config: Logic.parseConfig(shellJsonFile.text, "han.idle-suspend")
  readonly property bool serviceEnabled: !!config.enabled
  readonly property int timeoutSeconds: Logic.activeTimeoutSeconds(config, UPower.onBattery)

  property bool suspending: false
  property double lastSuspendAtMs: 0
  property string lastAction: "ready"
  property string lastActionAt: ""

  function logEvent(msg) {
    root.lastAction = msg
    root.lastActionAt = new Date().toISOString()
    console.log("han.idle-suspend " + root.lastActionAt + " " + msg)
  }

  function rearmIdleMonitor() {
    if (!idleMonitor.isIdle && !rearmTimer.running) rearmTimer.restart()
  }

  function trySuspend() {
    var gate = Logic.canAttemptSuspend({
      enabled: root.serviceEnabled,
      timeoutSeconds: root.timeoutSeconds,
      isIdle: idleMonitor.isIdle,
      suspending: root.suspending,
      stayAwake: false,
      suspendDisabled: false,
      appInhibitorsCount: 0,
      lastSuspendAtMs: root.lastSuspendAtMs,
      nowMs: Date.now()
    })
    if (!gate.ok) {
      root.logEvent("skip-" + gate.reason)
      if (gate.reason === "cooldown" && idleMonitor.isIdle && root.timeoutSeconds > 0) {
        rearmTimer.restart()
      }
      return
    }
    if (!preflightProcess.running) {
      preflightProcess.running = true
    }
  }

  onTimeoutSecondsChanged: rearmIdleMonitor()

  WatchedFile {
    id: shellJsonFile
    path: root.home + "/.config/omarchy/shell.json"
  }

  IdleMonitor {
    id: idleMonitor
    enabled: !root.suspending && root.timeoutSeconds > 0 && !rearmTimer.running
    timeout: Math.max(1, root.timeoutSeconds)
    respectInhibitors: true
    onIsIdleChanged: {
      if (isIdle) root.trySuspend()
    }
  }

  // Re-arms IdleMonitor cleanly after timeout changes, skipped checks, or wake.
  Timer {
    id: rearmTimer
    interval: 5000
    repeat: false
  }

  Process {
    id: preflightProcess
    command: [
      "bash",
      "-lc",
      "if [[ -f \"$HOME/.local/state/omarchy/indicators/stay-awake\" ]]; then " +
        "echo STAY_AWAKE; " +
      "elif [[ -f \"$HOME/.local/state/omarchy/toggles/suspend-off\" ]] || omarchy-sleep-disabled >/dev/null 2>&1; then " +
        "echo SUSPEND_DISABLED; " +
      "else " +
        "timeout 2s omarchy-shell idle status 2>/dev/null || echo '{}'; " +
      "fi"
    ]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var pre = Logic.parsePreflightOutput(text)
        var gate = Logic.canAttemptSuspend({
          enabled: root.serviceEnabled,
          timeoutSeconds: root.timeoutSeconds,
          isIdle: idleMonitor.isIdle,
          suspending: root.suspending,
          stayAwake: pre.stayAwake,
          suspendDisabled: pre.suspendDisabled,
          appInhibitorsCount: pre.appInhibitorsCount,
          lastSuspendAtMs: root.lastSuspendAtMs,
          nowMs: Date.now()
        })
        if (!gate.ok) {
          root.logEvent("skip-" + gate.reason)
          if (idleMonitor.isIdle && root.timeoutSeconds > 0) {
            rearmTimer.restart()
          }
          return
        }
        root.suspending = true
        root.lastSuspendAtMs = Date.now()
        root.logEvent("suspend timeout=" + root.timeoutSeconds + "s onBattery=" + UPower.onBattery)
        suspendProcess.running = true
      }
    }
  }

  Process {
    id: suspendProcess
    command: ["systemctl", "suspend"]
    onExited: function(exitCode) {
      root.suspending = false
      root.lastSuspendAtMs = Date.now()
      root.logEvent(exitCode === 0 ? "resumed" : "suspend-failed code=" + exitCode)
      rearmTimer.restart()
    }
  }

  Process {
    id: sleepMonitorProc
    command: [
      "stdbuf",
      "-oL",
      "gdbus",
      "monitor",
      "--system",
      "--dest",
      "org.freedesktop.login1",
      "--object-path",
      "/org/freedesktop/login1"
    ]
    stdout: SplitParser {
      onRead: function(line) {
        var s = String(line || "")
        if (s.indexOf("PrepareForSleep (true") !== -1) {
          root.suspending = true
          root.lastSuspendAtMs = Date.now()
          root.logEvent("system-sleep")
        } else if (s.indexOf("PrepareForSleep (false") !== -1) {
          root.suspending = false
          root.lastSuspendAtMs = Date.now()
          rearmTimer.restart()
          root.logEvent("woke-from-sleep")
        }
      }
    }
  }

  Component.onCompleted: {
    sleepMonitorProc.running = true
    logEvent("service-ready timeout=" + root.timeoutSeconds + "s onBattery=" + UPower.onBattery)
  }

  Component.onDestruction: {
    rearmTimer.stop()
    sleepMonitorProc.running = false
  }

  ShellIpc {
    target: "han.idle-suspend"

    function status(): string {
      return JSON.stringify({
        enabled: root.serviceEnabled,
        onBattery: UPower.onBattery,
        batteryTimeoutSeconds: root.config.batteryTimeoutSeconds,
        acTimeoutSeconds: root.config.acTimeoutSeconds,
        activeTimeoutSeconds: root.timeoutSeconds,
        idle: idleMonitor.isIdle,
        suspending: root.suspending,
        lastAction: root.lastAction,
        lastActionAt: root.lastActionAt
      })
    }
  }
}
