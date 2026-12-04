import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible StayAwake indicator. Queries the idle service over IPC
// (`omarchy-shell idle status`) with bounded periodic reconciliation and
// toggles via the idle IPC target.
BarIndicator {
  id: root

  property bool stayAwake: false
  property bool stateUnknown: false
  property int retryFailures: 0
  property bool refreshPending: false

  active: stayAwake || stateUnknown
  // A mug without a saucer, which drew a line under the cup.
  activeText: ""
  inactiveText: ""
  activeTooltipText: stayAwake ? I18n.t("bar.allowIdleLock") : I18n.t("bar.stayAwake")
  inactiveTooltipText: I18n.t("bar.stayAwake")
  labelText: stateUnknown && !stayAwake && !vertical ? "?" : ""

  function handleProbeFailure() {
    root.stateUnknown = true
    root.retryFailures = Math.min(root.retryFailures + 1, 6)
    retryTimer.restart()
  }

  function refresh() {
    if (stateProbe.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    retryTimer.stop()
    stateProbe.sawExit = false
    stateProbe.running = true
    if (!stateProbe.running && !stateProbe.sawExit) {
      stateProbe.sawExit = true
      root.handleProbeFailure()
    }
  }

  function toggle() {
    if (root.stateUnknown) {
      root.refresh()
      return
    }
    if (toggleProc.running) return
    var action = root.stayAwake ? "enable" : "disable"
    toggleProc.command = [
      "bash", "-c",
      "timeout -k 1 5 omarchy-shell idle \"$1\" >/dev/null && timeout -k 1 5 omarchy-shell -q omarchy.indicators refresh",
      "bash", action
    ]
    toggleProc.running = true
  }

  Component.onCompleted: refresh()

  Connections {
    target: root.indicatorHost
    ignoreUnknownSignals: true
    function onRefreshRequested() { root.refresh() }
    function onRevealInactiveIndicatorsChanged() {
      if (root.indicatorHost && root.indicatorHost.revealInactiveIndicators) root.refresh()
    }
  }

  Timer {
    id: retryTimer
    interval: Math.min(1000 * Math.pow(2, Math.max(0, root.retryFailures - 1)), 15000)
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    interval: 5000
    repeat: true
    running: !root.stateUnknown
    onTriggered: root.refresh()
  }

  // Query the live idle service over IPC instead of trusting the persistence
  // file alone; cap output to 64 KiB so large appInhibitors arrays fit without
  // spawning Python on every poll, and validate stayAwakeStateLoaded === true
  // so unavailable, oversized, or malformed responses stay visible as unknown.
  Process {
    id: stateProbe
    property bool sawExit: false
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 omarchy-shell idle status | head -c 65537"]
    stdout: StdioCollector { id: stateOut }
    onRunningChanged: {
      if (running) sawExit = false
      else if (!sawExit) {
        sawExit = true
        root.handleProbeFailure()
        if (root.refreshPending) Qt.callLater(root.refresh)
      }
    }
    onExited: function(exitCode) {
      sawExit = true
      var ok = false
      var raw = String(stateOut.text || "")
      if (exitCode === 0 && raw.length <= 65536) {
        try {
          var data = JSON.parse(raw.trim())
          if (data && data.stayAwakeStateLoaded === true && typeof data.stayAwake === "boolean") {
            root.stayAwake = data.stayAwake
            root.stateUnknown = false
            root.retryFailures = 0
            retryTimer.stop()
            ok = true
          }
        } catch (error) {
        }
      }
      if (!ok) root.handleProbeFailure()
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  Process {
    id: toggleProc
    onExited: function() { root.refresh() }
  }

  onPressed: function() { root.toggle() }
}
