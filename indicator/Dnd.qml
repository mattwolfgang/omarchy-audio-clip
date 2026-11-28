import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Clone-compatible Do Not Disturb indicator. Uses the first-party notifications
// service when available; in a cloned indicators widget it reads quiet.json and
// talks to the notifications IPC target.
BarIndicator {
  id: root

  readonly property var notificationService: bar?.shell?.firstPartyServiceFor("omarchy.notifications")
  property bool fallbackDnd: false
  property bool refreshPending: false

  active: notificationService ? notificationService.doNotDisturb : fallbackDnd
  activeText: "󰂛"
  inactiveText: "󰂛"
  activeTooltipText: I18n.t("bar.allowNotifications")
  inactiveTooltipText: I18n.t("bar.silenceNotifications")

  function applyQuietText(raw) {
    if (root.notificationService) return
    var text = String(raw || "").slice(0, 1024).trim()
    if (!text) return
    try {
      var data = JSON.parse(text)
      if (data && typeof data.dnd === "boolean") root.fallbackDnd = data.dnd
    } catch (error) {
    }
  }

  function refresh() {
    if (root.notificationService) return
    if (stateProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    stateProc.running = true
  }

  Component.onCompleted: refresh()

  WatchedFile {
    id: quietFile
    path: !root.notificationService ? Quickshell.env("HOME") + "/.local/state/omarchy/notifications/quiet.json" : ""
    onTextChanged: root.applyQuietText(text)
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
        if (text === "on") root.fallbackDnd = true
        else if (text === "off") root.fallbackDnd = false
      }
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  onPressed: function() {
    if (root.notificationService) {
      root.notificationService.setDoNotDisturb(!root.notificationService.doNotDisturb)
      return
    }
    var next = root.effectiveActive ? "off" : "on"
    Quickshell.execDetached([
      "bash", "-c",
      "timeout -k 1 5 omarchy-shell notifications setDnd \"$1\" >/dev/null && timeout -k 1 5 omarchy-shell -q omarchy.indicators refresh",
      "bash", next
    ])
  }
}
