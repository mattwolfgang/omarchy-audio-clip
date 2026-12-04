import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible Do Not Disturb indicator. Queries and toggles through the
// notifications IPC target with bounded periodic reconciliation.
BarIndicator {
  id: root

  property bool dnd: false
  property bool stateUnknown: false
  property int retryFailures: 0
  property bool refreshPending: false

  active: dnd || stateUnknown
  activeText: "󰂛"
  inactiveText: "󰂛"
  activeTooltipText: dnd ? I18n.t("bar.allowNotifications") : I18n.t("bar.silenceNotifications")
  inactiveTooltipText: I18n.t("bar.silenceNotifications")
  labelText: stateUnknown && !dnd && !vertical ? "?" : ""

  function handleStateFailure() {
    root.stateUnknown = true
    root.retryFailures = Math.min(root.retryFailures + 1, 6)
    retryTimer.restart()
  }

  function refresh() {
    if (stateProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    retryTimer.stop()
    stateProc.sawExit = false
    stateProc.running = true
    if (!stateProc.running && !stateProc.sawExit) {
      stateProc.sawExit = true
      root.handleStateFailure()
    }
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

  Process {
    id: stateProc
    property bool sawExit: false
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 omarchy-shell notifications isDnd | head -c 16"]
    stdout: StdioCollector { id: stateOut }
    onRunningChanged: {
      if (running) sawExit = false
      else if (!sawExit) {
        sawExit = true
        root.handleStateFailure()
        if (root.refreshPending) Qt.callLater(root.refresh)
      }
    }
    onExited: function(exitCode) {
      sawExit = true
      var text = String(stateOut.text || "").slice(0, 16).trim()
      if (exitCode === 0 && (text === "on" || text === "off")) {
        root.dnd = text === "on"
        root.stateUnknown = false
        root.retryFailures = 0
        retryTimer.stop()
      } else {
        root.handleStateFailure()
      }
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  Process {
    id: toggleProc
    onExited: function() { root.refresh() }
  }

  onPressed: function() {
    if (root.stateUnknown) {
      root.refresh()
      return
    }
    if (toggleProc.running) return
    var next = root.dnd ? "off" : "on"
    toggleProc.command = [
      "bash", "-c",
      "timeout -k 1 5 omarchy-shell notifications setDnd \"$1\" >/dev/null && timeout -k 1 5 omarchy-shell -q omarchy.indicators refresh",
      "bash", next
    ]
    toggleProc.running = true
  }
}
