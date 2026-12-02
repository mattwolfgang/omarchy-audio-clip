import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible Do Not Disturb indicator. Watches the notifications state
// directory and talks to the notifications IPC target.
BarIndicator {
  id: root

  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/notifications"
  property bool dnd: false
  property bool refreshPending: false

  active: dnd
  activeText: "󰂛"
  inactiveText: "󰂛"
  activeTooltipText: I18n.t("bar.allowNotifications")
  inactiveTooltipText: I18n.t("bar.silenceNotifications")

  function refresh() {
    if (stateProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    stateProc.running = true
  }

  Component.onCompleted: refresh()

  FileView {
    id: stateDirWatcher
    path: root.stateDir
    watchChanges: true
    printErrors: false
    onFileChanged: root.refresh()
  }

  Connections {
    target: root.indicatorHost
    ignoreUnknownSignals: true
    function onRefreshRequested() { root.refresh() }
  }

  Process {
    id: stateProc
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 omarchy-shell notifications isDnd | head -c 16"]
    stdout: StdioCollector { id: stateOut }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        var text = String(stateOut.text || "").slice(0, 16).trim()
        if (text === "on") root.dnd = true
        else if (text === "off") root.dnd = false
      }
      stateDirWatcher.reload()
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  onPressed: function() {
    var next = root.effectiveActive ? "off" : "on"
    Quickshell.execDetached([
      "bash", "-c",
      "timeout -k 1 5 omarchy-shell notifications setDnd \"$1\" >/dev/null && timeout -k 1 5 omarchy-shell -q omarchy.indicators refresh",
      "bash", next
    ])
  }
}
