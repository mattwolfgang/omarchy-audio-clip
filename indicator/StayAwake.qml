import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible StayAwake indicator. Watches the stay-awake state directory
// and toggles via the idle IPC target.
BarIndicator {
  id: root

  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/indicators"
  readonly property string stateFile: stateDir + "/stay-awake"
  property bool stayAwake: false
  property bool refreshPending: false

  active: stayAwake
  // A mug without a saucer, which drew a line under the cup.
  activeText: ""
  inactiveText: ""
  activeTooltipText: I18n.t("bar.allowIdleLock")
  inactiveTooltipText: I18n.t("bar.stayAwake")

  function refresh() {
    if (stateProbe.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    stateProbe.running = true
  }

  function toggle() {
    var action = root.effectiveActive ? "enable" : "disable"
    Quickshell.execDetached([
      "bash", "-c",
      "timeout -k 1 5 omarchy-shell idle \"$1\" >/dev/null && timeout -k 1 5 omarchy-shell -q omarchy.indicators refresh",
      "bash", action
    ])
  }

  Component.onCompleted: refresh()

  Connections {
    target: root.indicatorHost
    ignoreUnknownSignals: true
    function onRefreshRequested() { root.refresh() }
  }

  FileView {
    id: stateDirWatcher
    path: root.stateDir
    watchChanges: true
    printErrors: false
    onFileChanged: root.refresh()
  }

  Process {
    id: stateProbe
    command: ["timeout", "-k", "1", "2", "test", "-f", root.stateFile]
    onExited: function(exitCode) {
      if (exitCode === 0 || exitCode === 1) root.stayAwake = exitCode === 0
      stateDirWatcher.reload()
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  onPressed: function() { root.toggle() }
}
