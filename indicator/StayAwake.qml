import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible StayAwake indicator. Uses the first-party idle service when
// available; in a cloned indicators widget it watches the stay-awake state
// directory and toggles via the idle IPC target.
BarIndicator {
  id: root

  readonly property var idleService: bar?.shell?.firstPartyServiceFor("omarchy.idle")
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/indicators"
  readonly property string stateFile: stateDir + "/stay-awake"
  property bool fallbackStayAwake: false
  property bool refreshPending: false

  active: idleService ? idleService.stayAwake : fallbackStayAwake
  // A mug without a saucer, which drew a line under the cup.
  activeText: ""
  inactiveText: ""
  activeTooltipText: I18n.t("bar.allowIdleLock")
  inactiveTooltipText: I18n.t("bar.stayAwake")

  function refresh() {
    if (root.idleService) return
    if (stateProbe.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    stateProbe.running = true
  }

  function toggle() {
    if (root.idleService) {
      root.idleService.setIdleEnabled(root.effectiveActive)
      return
    }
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
    path: !root.idleService ? root.stateDir : ""
    watchChanges: !root.idleService
    printErrors: false
    onFileChanged: root.refresh()
  }

  Process {
    id: stateProbe
    command: ["test", "-f", root.stateFile]
    onExited: function(exitCode) {
      root.fallbackStayAwake = exitCode === 0
      if (!root.idleService) stateDirWatcher.reload()
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  onPressed: function() { root.toggle() }
}
