import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons as Commons
import qs.Ui

// Clone-compatible RemoteSession indicator. Runs the read-only gliff-server
// probe on Hyprland screencast events.
BarIndicator {
  id: root

  readonly property string omarchyPath: Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy"
  property bool sessionActive: false
  property var peers: []
  property bool refreshPending: false

  active: sessionActive
  activeText: "󰢹"
  activeTooltipText: peers.length > 0 ? Commons.I18n.t("bar.remoteSessionFrom").arg(peers.join(", ")) : Commons.I18n.t("bar.remoteSession")
  useActiveColor: true
  activeColor: Commons.Color.urgent
  revealWhenInactive: false

  function refresh() {
    if (probeProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    probeProc.running = true
  }

  function applyProbe(raw, truncated) {
    const text = String(raw || "").slice(0, 4096)
    const lines = text.split("\n")
    if (truncated && lines.length > 0 && !text.endsWith("\n")) lines.pop()
    let found = false
    const nextPeers = []
    for (let i = 0; i < lines.length; i++) {
      const parts = lines[i].trim().split(/\s+/)
      if (!/^\d+$/.test(parts[0] || "")) continue
      found = true
      const peer = (parts[1] || "").slice(0, 64)
      if (/^[A-Za-z0-9._:%-]+$/.test(peer) && nextPeers.indexOf(peer) === -1 && nextPeers.length < 16)
        nextPeers.push(peer)
    }
    root.sessionActive = found
    root.peers = nextPeers
  }

  Component.onCompleted: refresh()

  Connections {
    target: root.indicatorHost
    ignoreUnknownSignals: true
    function onRefreshRequested() { root.refresh() }
  }

  Connections {
    target: Hyprland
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
    running: root.sessionActive
    onTriggered: root.refresh()
  }

  Process {
    id: probeProc
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 bash \"$1\" | head -c 4096", "bash", root.omarchyPath + "/shell/plugins/services/remote-session/probe.sh"]
    stdout: StdioCollector { id: probeOut }
    onExited: function(exitCode) {
      if (exitCode === 0 || exitCode === 141) root.applyProbe(probeOut.text, exitCode === 141)
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }
}
