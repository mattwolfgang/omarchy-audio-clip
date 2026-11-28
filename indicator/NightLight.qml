import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible NightLight indicator. Uses the first-party nightlight
// service when available; in a cloned indicators widget it queries and toggles
// through the nightlight IPC target.
BarIndicator {
  id: root

  readonly property var nightlightService: bar?.shell?.firstPartyServiceFor("omarchy.nightlight")
  property bool fallbackEnabled: false
  property bool refreshPending: false

  active: nightlightService ? nightlightService.enabled : fallbackEnabled
  activeText: "󰔎"
  inactiveText: "󰔎"
  activeTooltipText: I18n.t("bar.dayLight")
  inactiveTooltipText: I18n.t("bar.nightLight")

  function refresh() {
    if (root.nightlightService) return
    if (statusProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    statusProc.running = true
  }

  function toggle() {
    if (root.nightlightService) {
      root.nightlightService.setNightlight(!root.effectiveActive)
      return
    }
    var action = root.effectiveActive ? "disable" : "enable"
    Quickshell.execDetached([
      "bash", "-c",
      "timeout -k 1 5 omarchy-shell nightlight \"$1\" >/dev/null && timeout -k 1 5 omarchy-shell -q omarchy.indicators refresh",
      "bash", action
    ])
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
  // file; keep the clone in sync with a bounded periodic check (only on the
  // non-active copy so an active indicator never polls twice).
  Timer {
    interval: 5000
    repeat: true
    running: !root.nightlightService && root.indicatorBlock !== "active"
    onTriggered: root.refresh()
  }

  Process {
    id: statusProc
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 omarchy-shell nightlight status | head -c 256"]
    stdout: StdioCollector { id: statusOut }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        try {
          var data = JSON.parse(String(statusOut.text || "").slice(0, 256).trim())
          if (data && typeof data.enabled === "boolean") root.fallbackEnabled = data.enabled
        } catch (error) {
        }
      }
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  onPressed: function() { root.toggle() }
}
