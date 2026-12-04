import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible NightLight indicator. Queries and toggles through the
// nightlight IPC target.
BarIndicator {
  id: root

  property bool nightlightEnabled: false
  property bool stateUnknown: false
  property int retryFailures: 0
  property bool refreshPending: false

  active: nightlightEnabled || stateUnknown
  activeText: "󰔎"
  inactiveText: "󰔎"
  activeTooltipText: nightlightEnabled ? I18n.t("bar.dayLight") : I18n.t("bar.nightLight")
  inactiveTooltipText: I18n.t("bar.nightLight")
  labelText: stateUnknown && !nightlightEnabled && !vertical ? "?" : ""

  function handleStatusFailure() {
    root.stateUnknown = true
    root.retryFailures = Math.min(root.retryFailures + 1, 6)
    retryTimer.restart()
  }

  function refresh() {
    if (statusProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    retryTimer.stop()
    statusProc.sawExit = false
    statusProc.running = true
    if (!statusProc.running && !statusProc.sawExit) {
      statusProc.sawExit = true
      root.handleStatusFailure()
    }
  }

  function toggle() {
    if (root.stateUnknown) {
      root.refresh()
      return
    }
    if (toggleProc.running) return
    var action = root.nightlightEnabled ? "disable" : "enable"
    toggleProc.command = [
      "bash", "-c",
      "timeout -k 1 5 omarchy-shell nightlight \"$1\" >/dev/null && timeout -k 1 5 omarchy-shell -q omarchy.indicators refresh",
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

  // External toggles (`omarchy toggle nightlight`) refresh the nightlight
  // service without emitting omarchy.indicators refresh or writing a state
  // file; keep the clone in sync with a bounded periodic reconciliation check.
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

  Process {
    id: statusProc
    property bool sawExit: false
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 omarchy-shell nightlight status | head -c 256"]
    stdout: StdioCollector { id: statusOut }
    onRunningChanged: {
      if (running) sawExit = false
      else if (!sawExit) {
        sawExit = true
        root.handleStatusFailure()
        if (root.refreshPending) Qt.callLater(root.refresh)
      }
    }
    onExited: function(exitCode) {
      sawExit = true
      var ok = false
      if (exitCode === 0) {
        try {
          var data = JSON.parse(String(statusOut.text || "").slice(0, 256).trim())
          if (data && typeof data.enabled === "boolean") {
            root.nightlightEnabled = data.enabled
            root.stateUnknown = false
            root.retryFailures = 0
            retryTimer.stop()
            ok = true
          }
        } catch (error) {
        }
      }
      if (!ok) root.handleStatusFailure()
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  Process {
    id: toggleProc
    onExited: function() { root.refresh() }
  }

  onPressed: function() { root.toggle() }
}
