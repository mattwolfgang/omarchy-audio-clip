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
// time it starts or stops. A bounded 5-second reconciliation check also runs
// independently while idle or recording so a missed notification cannot leave
// an active recording hidden. When a read fails, it keeps a visible recording
// or unknown-state indication and retries with bounded backoff until state is
// confirmed.
BarIndicator {
  id: root

  readonly property string pluginDir: "../../io.github.mattwolfgang.audio-clip-recorder"
  readonly property string ipcTarget: "audio-clip-recorder"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl(root.pluginDir + "/i18n") }

  // Whether the recorder answered at all: without it, nothing to reveal.
  property bool available: false
  // Stays true across failed state reads until "idle" is explicitly confirmed.
  property bool recording: false
  // True whenever the last state read failed or returned malformed output.
  property bool stateUnknown: false
  property int retryFailures: 0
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
    retryTimer.stop()
    stateProc.sawExit = false
    stateProc.running = true
    if (!stateProc.running && !stateProc.sawExit) {
      stateProc.sawExit = true
      root.handleStateFailure()
    }
  }

  function handleStateFailure() {
    // Keep a visible recording or unknown-state indication until "idle" is
    // explicitly confirmed, and schedule a bounded reconciliation retry.
    root.stateUnknown = true
    root.available = true
    root.retryFailures = Math.min(root.retryFailures + 1, 6)
    root.now = Date.now()
    retryTimer.restart()
  }

  function call(method) {
    if (actionProc.running) return
    actionProc.command = ["bash", "-c", "timeout -k 1 5 omarchy-shell \"$1\" \"$2\"; rc=$?; exit $rc", "bash", root.ipcTarget, method]
    actionProc.running = true
  }

  active: recording || stateUnknown
  revealWhenInactive: available
  // An empty glyph would hide the indicator; the icon below draws instead.
  activeText: " "
  inactiveText: " "
  activeTooltipText: recording
    ? (stateUnknown ? strings.t("tooltip.stopUnverified").arg(elapsedText) : strings.t("tooltip.stop").arg(elapsedText))
    : strings.t("tooltip.unknown")
  inactiveTooltipText: strings.t("tooltip.start")
  useActiveColor: true
  labelText: showTimer ? (recording ? elapsedText : (stateUnknown ? "?" : "")) : ""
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

    function version(): string { return "2" }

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
    function onRevealInactiveIndicatorsChanged() {
      if (root.indicatorHost && root.indicatorHost.revealInactiveIndicators) root.refresh()
    }
  }

  // Answers "recording <start time in ms>" or "idle", read with a deadline
  // and at most 64 bytes.
  Process {
    id: stateProc
    property bool sawExit: false
    // head caps the reply before the shell buffers any of it. Calls stateV2 so
    // Service.qml knows an up-to-date idle-reconciling indicator is active.
    command: ["bash", "-c", "set -o pipefail; timeout -k 1 2 omarchy-shell \"$1\" stateV2 | head -c 64", "bash", root.ipcTarget]
    stdout: StdioCollector { id: stateOut }
    onRunningChanged: {
      if (running) {
        sawExit = false
      } else if (!sawExit) {
        sawExit = true
        root.handleStateFailure()
        if (root.refreshPending) Qt.callLater(root.refresh)
      }
    }
    onExited: function(exitCode) {
      sawExit = true
      var text = String(stateOut.text || "").slice(0, 64).trim()
      var match = /^recording (\d{1,15})$/.exec(text)
      if (exitCode === 0 && match !== null) {
        root.available = true
        root.recording = true
        root.stateUnknown = false
        root.retryFailures = 0
        root.startedAt = Number(match[1])
        root.now = Date.now()
        retryTimer.stop()
      } else if (exitCode === 0 && text === "idle") {
        root.available = true
        root.recording = false
        root.stateUnknown = false
        root.retryFailures = 0
        root.startedAt = 0
        root.now = Date.now()
        retryTimer.stop()
      } else {
        root.handleStateFailure()
      }
      if (root.refreshPending) Qt.callLater(root.refresh)
    }
  }

  Process {
    id: actionProc
  }

  // Bounded backoff retry whenever a state read failed or returned invalid data.
  Timer {
    id: retryTimer
    interval: Math.min(1000 * Math.pow(2, Math.max(0, root.retryFailures - 1)), 15000)
    repeat: false
    onTriggered: root.refresh()
  }

  // Bounded periodic reconciliation while idle or recording so a missed
  // start/stop IPC notification cannot leave an active recording hidden or
  // stuck indefinitely.
  Timer {
    id: reconcileTimer
    interval: 5000
    repeat: true
    running: !root.stateUnknown
    onTriggered: root.refresh()
  }

  // Follow-up check after an explicit toggle click in case the service's
  // refresh IPC notification is dropped.
  Timer {
    id: postActionTimer
    interval: 600
    repeat: false
    onTriggered: root.refresh()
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
    if (!root.available && !root.recording && !root.stateUnknown) return
    if (code === Qt.RightButton) {
      root.call("openFolder")
    } else if (code === Qt.LeftButton) {
      if (root.recording) {
        root.call("stop")
        postActionTimer.restart()
      } else if (root.stateUnknown) {
        // Never send toggle/start while state is unconfirmed; refresh instead.
        root.refresh()
      } else {
        root.call("start")
        postActionTimer.restart()
      }
    }
  }
}
