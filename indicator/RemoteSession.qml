import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons as Commons
import qs.Ui

// Clone-compatible RemoteSession indicator. Uses the first-party remote-session
// service when available; in a cloned indicators widget it runs the same
// read-only gliff-server probe on Hyprland screencast events.
BarIndicator {
  id: root

  readonly property var remoteSessionService: bar?.shell?.firstPartyServiceFor("omarchy.remote-session")
  readonly property string omarchyPath: Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy"
  property bool fallbackActive: false
  property var fallbackPeers: []
  property bool refreshPending: false

  readonly property var peers: remoteSessionService && Array.isArray(remoteSessionService.peers)
    ? remoteSessionService.peers : fallbackPeers

  active: remoteSessionService ? remoteSessionService.active : fallbackActive
  activeText: "󰢹"
  activeTooltipText: peers.length > 0 ? Commons.I18n.t("bar.remoteSessionFrom").arg(peers.join(", ")) : Commons.I18n.t("bar.remoteSession")
  useActiveColor: true
  activeColor: Commons.Color.urgent
  revealWhenInactive: false

  function refresh() {
    if (root.remoteSessionService) {
      root.remoteSessionService.refresh()
      return
    }
    if (probeProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    probeProc.running = true
  }

  function applyProbe(raw) {
    var lines = String(raw || "").slice(0, 4096).split("\n")
    var found = false
    var nextPeers = []
    for (var i = 0; i < lines.length; i++) {
      var parts = lines[i].trim().split(/\s+/)
      if (!parts[0]) continue
      found = true
      var peer = (parts[1] || "").slice(0, 64)
      if (/^[A-Za-z0-9._:%-]+$/.test(peer) && nextPeers.indexOf(peer) === -1 && nextPeers.length < 16)
        nextPeers.push(peer)
    }
    root.fallbackActive = found
    root.fallbackPeers = nextPeers
  }

  Component.onCompleted: if (!remoteSessionService) refresh()

  Connections {
    target: root.indicatorHost
    ignoreUnknownSignals: true
    function onRefreshRequested() { root.refresh() }
  }

  Connections {
    target: Hyprland
    enabled: !root.remoteSessionService
    function onRawEvent(event) {
      if (!event) return
      var name = String(event.name || "")
      if (name === "screencast" || name === "configreloaded") eventDebounce.restart()
    }
  }

  Timer {
    id: eventDebounce
    interval: 150
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    interval: 2000
    repeat: true
    running: !root.remoteSessionService && root.fallbackActive
    onTriggered: root.refresh()
  }

  Process {
    id: probeProc
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 bash \"$1\" | head -c 4096", "bash", root.omarchyPath + "/shell/plugins/services/remote-session/probe.sh"]
    stdout: StdioCollector { id: probeOut }
    onExited: function(exitCode) {
      if (exitCode === 0) root.applyProbe(probeOut.text)
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }
}
