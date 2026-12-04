import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons

// The one recorder for the whole shell.
//
// Omarchy builds a bar per monitor, so a recorder kept on the widget would
// exist once per screen. Every copy of the widget reads this object and calls
// its functions, and the keybinding reaches it over IPC:
//
//   omarchy-shell audio-clip-recorder toggle | start | stop | status
Item {
  id: root
  width: 0
  height: 0
  visible: false

  property var shell: null
  property var manifest: null

  readonly property string ipcName: "audio-clip-recorder"
  readonly property string script: decodeURIComponent(String(Qt.resolvedUrl("scripts/record.sh")).replace(/^file:\/\//, ""))
  // Hard limit on one clip; record.sh stops the recording itself when it is
  // reached, so a forgotten recording cannot fill the disk.
  readonly property int maxSeconds: 3600
  // How long a stop may take before the recorder's whole process group is
  // killed outright. pw-record normally closes the file within milliseconds.
  readonly property int stopGraceMs: 8000
  readonly property int maxPathLength: 4096

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property bool recording: recorder.running
  property bool stopping: false
  property double startedAt: 0
  property double now: Date.now()
  property string currentPath: ""
  property string lastPath: ""
  // Set when a stop had to kill the recorder, so the clip may be cut short.
  property bool forced: false
  readonly property int elapsedSeconds: recording ? Math.max(0, Math.floor((now - startedAt) / 1000)) : 0

  // Tooltips for the bar button and the indicator, kept here with the
  // plugin's translations so both follow a language switch.
  readonly property string startTooltip: strings.t("tooltip.start")
  readonly property string stopTooltip: strings.t("tooltip.stop").arg(formatDuration(elapsedSeconds))

  // The indicators group (if the AudioClip indicator is in it) cannot reach
  // this service directly; tell it to ask again whenever recording starts or
  // stops, retrying briefly on transient IPC failures.
  property bool indicatorRefreshPending: false
  property int indicatorRefreshAttempts: 0
  readonly property int maxIndicatorRefreshAttempts: 3

  function launchIndicatorRefresh() {
    indicatorRefreshProc.sawExit = false
    indicatorRefreshProc.running = true
    if (!indicatorRefreshProc.running && !indicatorRefreshProc.sawExit) {
      indicatorRefreshProc.sawExit = true
      if (root.indicatorRefreshPending) {
        root.indicatorRefreshPending = false
        Qt.callLater(root.notifyIndicator)
      } else if (root.indicatorRefreshAttempts < root.maxIndicatorRefreshAttempts) {
        root.indicatorRefreshAttempts += 1
        indicatorRefreshRetry.restart()
      }
    }
  }

  function notifyIndicator() {
    root.indicatorRefreshAttempts = 0
    indicatorRefreshRetry.stop()
    if (indicatorRefreshProc.running) {
      root.indicatorRefreshPending = true
      return
    }
    root.indicatorRefreshPending = false
    root.launchIndicatorRefresh()
  }

  onRecordingChanged: notifyIndicator()

  function start() {
    // Also wait for the last clip's check, which reads that clip's details.
    if (recorder.running || checker.running) return
    root.currentPath = ""
    root.stopping = false
    root.forced = false
    root.startedAt = Date.now()
    root.now = root.startedAt
    recorder.running = true
  }

  function stop() {
    if (!recorder.running || root.stopping) return
    root.stopping = true
    recorder.signal(2) // SIGINT: pw-record closes the file cleanly
    killTimer.restart()
  }

  function toggle() {
    if (recorder.running) stop()
    else start()
  }

  property double lastOpenFolderAt: 0

  // One at a time plus a short cooldown so repeated clicks or IPC calls cannot
  // pile up desktop openers.
  function openFolder() {
    var now = Date.now()
    if (folderOpener.running || now - root.lastOpenFolderAt < 3000) return
    root.lastOpenFolderAt = now
    folderOpener.running = true
  }

  function fileName(path) {
    var i = path.lastIndexOf("/")
    return i === -1 ? path : path.slice(i + 1)
  }

  function folderOf(path) {
    var i = path.lastIndexOf("/")
    return i <= 0 ? "/" : path.slice(0, i)
  }

  function formatDuration(seconds) {
    var total = Math.max(0, Math.floor(seconds))
    var h = Math.floor(total / 3600)
    var m = Math.floor((total % 3600) / 60)
    var s = total % 60
    function pad(n) { return (n < 10 ? Commons.I18n.formatNumber(0) : "") + Commons.I18n.formatNumber(n) }
    return h > 0
      ? Commons.I18n.formatNumber(h) + ":" + pad(m) + ":" + pad(s)
      : Commons.I18n.formatNumber(m) + ":" + pad(s)
  }

  // Bounded single-flight notification queue so repeated failed starts cannot
  // accumulate detached subprocesses.
  property var notifyQueue: []

  function startNextNotify() {
    if (notifyProc.running || root.notifyQueue.length === 0) return
    var next = root.notifyQueue[0]
    root.notifyQueue = root.notifyQueue.slice(1)
    notifyProc.command = ["bash", "-c", "timeout -k 1 \"$1\" \"${@:2}\"; rc=$?; exit $rc", "bash", "5"].concat(next)
    notifyProc.sawExit = false
    notifyProc.running = true
    if (!notifyProc.running && !notifyProc.sawExit) {
      notifyProc.sawExit = true
      if (root.notifyQueue.length > 0) Qt.callLater(root.startNextNotify)
    }
  }

  function notify(headline, body, urgency, actions) {
    var argv = ["omarchy-notification-send", "--app-name", "Audio Clip Recorder",
      "-u", urgency, "-g", "󰎆", headline, body].concat(actions || [])
    var q = root.notifyQueue.slice(-3)
    q.push(argv)
    root.notifyQueue = q
    root.startNextNotify()
  }

  function finished(exitCode) {
    killTimer.stop()
    var seconds = (Date.now() - root.startedAt) / 1000
    var path = root.currentPath
    root.stopping = false
    if (path === "") {
      var reason = exitCode === 3 ? strings.t("error.noRecorder")
        : exitCode === 4 ? strings.t("error.folder")
        : strings.t("error.generic")
      root.notify(strings.t("notify.failed"), reason, "normal")
      return
    }
    checker.path = path
    checker.seconds = seconds
    checker.hitLimit = exitCode === 124
    // 124 = hit max duration, 130 = SIGINT stop, 143 = SIGTERM stop.
    // Any other non-zero exit (137 SIGKILL, crash, ENOSPC) means the clip may
    // be cut short and should warn the user instead of announcing a clean save.
    checker.forced = root.forced || (exitCode !== 0 && exitCode !== 124 && exitCode !== 130 && exitCode !== 143)
    checker.running = true
  }

  // A recorder that exits at once (no microphone, PipeWire down) leaves an
  // empty file behind; this checks the clip has content before announcing it.
  Process {
    id: checker
    property string path: ""
    property real seconds: 0
    property bool hitLimit: false
    property bool forced: false
    command: ["bash", "-c", "timeout -k 1 2 stat -c %s -- \"$1\"; rc=$?; exit $rc", "bash", path]
    // stat prints one number; nothing more can arrive.
    stdout: StdioCollector { id: sizeOut }
    onExited: function(exitCode) {
      var text = String(sizeOut.text || "").slice(0, 32).trim()
      var size = /^\d{1,15}$/.test(text) ? Number(text) : -1
      if (exitCode !== 0 || size < 0) {
        // Could not look at the clip: keep it, and say where it is.
        root.notify(strings.t("notify.unchecked"), checker.path, "normal", [
          "--action", strings.t("action.folder"), "xdg-open", root.folderOf(checker.path)
        ])
      } else if (size > 64) {
        root.lastPath = checker.path
        var body = strings.t("notify.savedBody")
          .arg(root.fileName(checker.path)).arg(root.formatDuration(checker.seconds))
        if (checker.hitLimit) body += "\n" + strings.t("notify.limit").arg(root.formatDuration(root.maxSeconds))
        if (checker.forced) body += "\n" + strings.t("notify.forced")
        root.notify(strings.t("notify.saved"), body, "low", [
          "--action", strings.t("action.play"), "xdg-open", checker.path,
          "--action", strings.t("action.folder"), "xdg-open", root.folderOf(checker.path)
        ])
      } else {
        // record.sh deletes the clip only if it is one of its own and empty.
        if (!discardProc.running) {
          discardProc.command = ["bash", "-c", "timeout -k 1 5 bash \"$1\" discard \"$2\"; rc=$?; exit $rc", "bash", root.script, checker.path]
          discardProc.running = true
        }
        root.notify(strings.t("notify.failed"), strings.t("error.empty"), "normal")
      }
    }
  }

  Process {
    id: recorder
    // record.sh runs pw-record under a detached-session supervisor watching a
    // control pipe, so even an abrupt SIGKILL on unload closes the recording
    // cleanly and escalates to SIGKILL after 5 s if pw-record ignores SIGINT.
    command: ["setpriv", "--pdeathsig", "TERM", "bash", root.script, "record", String(root.maxSeconds)]
    // The only stdout line is the new clip's path. Anything else is ignored,
    // and a line too long to be a path is never kept.
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: function(line) {
        if (root.currentPath !== "") return
        if (line.length > 1 && line.length <= root.maxPathLength && line.charAt(0) === "/")
          root.currentPath = line
      }
    }
    onExited: function(exitCode) { root.finished(exitCode) }
  }

  // Notifies the optional cloned indicators widget when recording state changes.
  // Bounded to 5 s with up to 3 attempts on failure so transient IPC glitches
  // do not leave the indicator out of sync.
  Process {
    id: indicatorRefreshProc
    property bool sawExit: false
    command: ["bash", "-c", "timeout -k 1 5 omarchy-shell -q audio-clip-recorder.indicator refresh; rc=$?; exit $rc"]
    onRunningChanged: {
      if (running) {
        sawExit = false
      } else if (!sawExit) {
        sawExit = true
        if (root.indicatorRefreshPending) {
          root.indicatorRefreshPending = false
          Qt.callLater(root.notifyIndicator)
        } else if (root.indicatorRefreshAttempts < root.maxIndicatorRefreshAttempts) {
          root.indicatorRefreshAttempts += 1
          indicatorRefreshRetry.restart()
        }
      }
    }
    onExited: function(exitCode) {
      sawExit = true
      if (root.indicatorRefreshPending) {
        root.indicatorRefreshPending = false
        Qt.callLater(root.notifyIndicator)
        return
      }
      if (exitCode !== 0 && root.indicatorRefreshAttempts < root.maxIndicatorRefreshAttempts) {
        root.indicatorRefreshAttempts += 1
        indicatorRefreshRetry.restart()
      } else {
        root.indicatorRefreshAttempts = 0
        indicatorRefreshRetry.stop()
      }
    }
  }

  Timer {
    id: indicatorRefreshRetry
    interval: 1000 * Math.pow(2, Math.max(0, root.indicatorRefreshAttempts - 1))
    repeat: false
    onTriggered: {
      if (!indicatorRefreshProc.running) root.launchIndicatorRefresh()
    }
  }

  Process {
    id: notifyProc
    property bool sawExit: false
    onRunningChanged: {
      if (running) sawExit = false
      else if (!sawExit) {
        sawExit = true
        if (root.notifyQueue.length > 0) Qt.callLater(root.startNextNotify)
      }
    }
    onExited: function() {
      sawExit = true
      if (root.notifyQueue.length > 0) Qt.callLater(root.startNextNotify)
    }
  }

  Process {
    id: discardProc
  }

  // Opens the clips folder. Wrapped in bash + timeout so even if Quickshell
  // SIGKILLs the direct child on component unload, timeout still runs to its
  // 5 s deadline and terminates any stalled opener process group.
  Process {
    id: folderOpener
    command: ["bash", "-c", "timeout -k 1 5 bash \"$1\" open-folder; rc=$?; exit $rc", "bash", root.script]
  }

  Timer {
    id: killTimer
    interval: root.stopGraceMs
    // record.sh runs pw-record under a detached-session supervisor watching a
    // control pipe; SIGKILLing record.sh closes the pipe and triggers the
    // supervisor's SIGINT -> SIGKILL escalation if pw-record is still stuck.
    onTriggered: {
      root.forced = true
      if (recorder.running) recorder.signal(9)
    }
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.recording
    onTriggered: root.now = Date.now()
  }

  ShellIpc {
    target: root.ipcName

    function toggle(): void { root.toggle() }
    function start(): void { root.start() }
    function stop(): void { root.stop() }
    function status(): string { return root.recording ? "recording" : "idle" }
    // For the indicator: the start time lets it run its own elapsed timer.
    function state(): string { return root.recording ? "recording " + Math.floor(root.startedAt) : "idle" }
    function openFolder(): void { root.openFolder() }
  }
}
