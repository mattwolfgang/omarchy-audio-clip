import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
// The plugin's folder, for ClipIcon. This file is copied into a cloned
// indicators widget (<plugins>/<you>.indicators/indicators/), two levels down
// from the plugins folder, so the path reaches the installed plugin beside it.
import "../../io.github.mattwolfgang.audio-clip-recorder"

// Audio Clip Recorder as a member of the bar's indicators group, beside
// screen recording and stay awake: grayed out and shown on hover while idle;
// always shown, in the urgent color, with the elapsed time while recording.
//
// Omarchy lets a plugin reach only its own service, and this file belongs to
// the indicators widget, so it talks to the recorder the way the screen
// recording indicator talks to its recorder: it asks for the state over IPC
// when the indicators are refreshed, and the recorder refreshes them each
// time it starts or stops. No polling.
BarIndicator {
  id: root

  readonly property string pluginDir: "../../io.github.mattwolfgang.audio-clip-recorder"
  readonly property string ipcTarget: "audio-clip-recorder"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl(root.pluginDir + "/i18n") }

  // Whether the recorder answered at all: without it, nothing to reveal.
  property bool available: false
  property bool recording: false
  property double startedAt: 0
  property double now: Date.now()
  property bool refreshPending: false

  readonly property int elapsedSeconds: recording && startedAt > 0 ? Math.max(0, Math.floor((now - startedAt) / 1000)) : 0
  readonly property bool showTimer: effectiveActive && !vertical
  readonly property string elapsedText: formatDuration(elapsedSeconds)

  function formatDuration(seconds) {
    var total = Math.max(0, Math.floor(seconds))
    var m = Math.floor(total / 60)
    var s = total % 60
    return Commons.I18n.formatNumber(m) + ":" + (s < 10 ? Commons.I18n.formatNumber(0) : "") + Commons.I18n.formatNumber(s)
  }

  function refresh() {
    if (stateProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    stateProc.running = true
  }

  function call(method) {
    Quickshell.execDetached(["timeout", "-k", "1", "5", "omarchy-shell", root.ipcTarget, method])
  }

  active: recording
  revealWhenInactive: available
  // An empty glyph would hide the indicator; the icon below draws instead.
  activeText: " "
  inactiveText: " "
  activeTooltipText: strings.t("tooltip.stop").arg(elapsedText)
  inactiveTooltipText: strings.t("tooltip.start")
  useActiveColor: true
  labelText: showTimer ? elapsedText : ""
  // Widened for the timer, sized for the widest it gets ("59:59") so the
  // bar does not shift as the seconds tick.
  fixedWidth: vertical ? -1 : Style.bar.statusSlot + (showTimer ? Math.ceil(timerMetrics.width) + Style.space(4) : 0)

  Component.onCompleted: refresh()

  // The recorder's refresh call. The clone shares no IPC name with the
  // built-in indicators (two handlers for one name reach only the first), so
  // this indicator has its own. Only the first instance's handler answers;
  // it refreshes every monitor's copy of the clone, as the built-in does.
  ShellIpc {
    target: "audio-clip-recorder.indicator"

    function refresh(): void {
      if (root.indicatorHost && typeof root.indicatorHost.broadcast === "function")
        root.indicatorHost.broadcast("refresh")
      else
        root.refresh()
    }
  }

  Connections {
    target: root.indicatorHost
    ignoreUnknownSignals: true
    function onRefreshRequested() { root.refresh() }
  }

  // Answers "recording <start time in ms>" or "idle", read with a deadline
  // and at most 64 bytes.
  Process {
    id: stateProc
    // head caps the reply before the shell buffers any of it.
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 omarchy-shell \"$1\" state | head -c 64", "bash", root.ipcTarget]
    stdout: StdioCollector { id: stateOut }
    onExited: function(exitCode) {
      var text = String(stateOut.text || "").slice(0, 64).trim()
      var match = /^recording (\d{1,15})$/.exec(text)
      root.available = exitCode === 0 && (match !== null || text === "idle")
      root.recording = root.available && match !== null
      root.startedAt = match ? Number(match[1]) : 0
      root.now = Date.now()
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.recording
    onTriggered: root.now = Date.now()
  }

  TextMetrics {
    id: timerMetrics
    font.family: root.fontFamily
    font.pixelSize: root.fontSize
    text: Commons.I18n.formatNumber(59) + ":" + Commons.I18n.formatNumber(59)
  }

  iconComponent: Component {
    Item {
      ClipIcon {
        x: (parent.width - width) / 2
        y: (parent.height - height) / 2
        iconSize: root.visualIconSize
        color: root.active && root.useActiveColor ? root.activeColor : root.foreground
        live: root.recording
      }
    }
  }

  onPressed: function(code) {
    if (!root.available) return
    if (code === Qt.RightButton) root.call("openFolder")
    else if (code === Qt.LeftButton) root.call("toggle")
  }
}
