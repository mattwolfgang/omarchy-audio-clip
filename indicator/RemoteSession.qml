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
  property bool stateUnknown: false
  property int retryFailures: 0
  property var peers: []
  property bool refreshPending: false

  active: sessionActive || stateUnknown
  pressable: false
  activeText: "󰢹"
  labelText: stateUnknown && !sessionActive && !vertical ? "?" : ""
  activeTooltipText: sessionActive
    ? (peers.length > 0 ? Commons.I18n.t("bar.remoteSessionFrom").arg(peers.join(", ")) : Commons.I18n.t("bar.remoteSession"))
    : Commons.I18n.t("bar.remoteSession") + " (?)"
  useActiveColor: true
  activeColor: Commons.Color.urgent
  revealWhenInactive: false

  function handleProbeFailure() {
    root.stateUnknown = true
    root.retryFailures = Math.min(root.retryFailures + 1, 6)
    retryTimer.restart()
  }

  function refresh() {
    if (probeProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    retryTimer.stop()
    probeProc.sawExit = false
    probeProc.running = true
    if (!probeProc.running && !probeProc.sawExit) {
      probeProc.sawExit = true
      root.handleProbeFailure()
    }
  }

  function applyProbe(raw, truncated) {
    const text = String(raw || "").slice(0, 4096)
    const lines = text.split("\n")
    if (truncated && lines.length > 0 && !text.endsWith("\n")) lines.pop()
    let found = false
    const nextPeers = []
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim()
      if (line === "") continue
      const parts = line.split(/\s+/)
      if (!/^\d+$/.test(parts[0] || "")) {
        root.handleProbeFailure()
        return
      }
      found = true
      const peer = (parts[1] || "").slice(0, 64)
      if (/^[A-Za-z0-9._:%-]+$/.test(peer) && nextPeers.indexOf(peer) === -1 && nextPeers.length < 16)
        nextPeers.push(peer)
    }
    root.sessionActive = found
    root.stateUnknown = false
    root.retryFailures = 0
    root.peers = nextPeers
    retryTimer.stop()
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
    id: retryTimer
    interval: Math.min(1000 * Math.pow(2, Math.max(0, root.retryFailures - 1)), 15000)
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    interval: root.sessionActive ? 2000 : 5000
    repeat: true
    running: !root.stateUnknown
    onTriggered: root.refresh()
  }

  Process {
    id: probeProc
    property bool sawExit: false
    // Distinguish pgrep exit 1 (confirmed no gliff-server) from exit >= 2
    // (lookup error) so probe failures stay visible as stateUnknown.
    command: [
      "bash", "-c",
      "set -o pipefail; timeout -k 1 2 bash -c 'pids=$(pgrep -x -u \"$(id -u)\" gliff-server); rc=$?; if [ \"$rc\" -eq 1 ]; then exit 0; fi; if [ \"$rc\" -ne 0 ]; then exit \"$rc\"; fi; for pid in $pids; do peer=$(tr \"\\0\" \"\\n\" <\"/proc/$pid/environ\" 2>/dev/null | sed -n \"s/^SSH_CONNECTION=\\([^ ]*\\).*/\\1/p\"); printf \"%s %s\\n\" \"$pid\" \"$peer\"; done' | head -c 4096"
    ]
    stdout: StdioCollector { id: probeOut }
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
      if (exitCode === 0 || exitCode === 141) root.applyProbe(probeOut.text, exitCode === 141)
      else root.handleProbeFailure()
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }
}
