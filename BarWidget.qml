import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// The bar button. Left click starts and stops a recording; right click opens
// the clips folder. While recording, the mark turns the urgent color, its
// waveform moves, and the elapsed time shows beside it.
//
// The recorder itself lives in Service.qml, so every monitor's bar shows the
// same recording and the keybinding works without a bar.
BarWidget {
  id: root
  moduleName: "io.github.mattwolfgang.audio-clip-recorder"

  // Looked up again on a timer because services load asynchronously and are
  // replaced when plugins hot-reload.
  property var service: null
  property var registeredService: null

  function bindService() {
    var host = root.bar && root.bar.shell ? root.bar.shell : null
    var found = host && typeof host.serviceFor === "function"
      ? host.serviceFor("io.github.mattwolfgang.audio-clip-recorder") : null
    if (found !== root.service) root.service = found
  }

  onServiceChanged: {
    if (root.registeredService && typeof root.registeredService.unregisterWidget === "function")
      root.registeredService.unregisterWidget()
    root.registeredService = root.service
    if (root.registeredService && typeof root.registeredService.registerWidget === "function")
      root.registeredService.registerWidget()
  }

  Component.onDestruction: {
    if (root.registeredService && typeof root.registeredService.unregisterWidget === "function")
      root.registeredService.unregisterWidget()
    root.registeredService = null
  }

  readonly property bool recording: service ? service.recording === true : false
  readonly property string elapsedText: recording ? service.formatDuration(service.elapsedSeconds) : ""

  readonly property bool showTimer: recording && !vertical

  TextMetrics {
    id: timerMetrics
    font.family: button.fontFamily
    font.pixelSize: button.fontSize
    text: Commons.I18n.formatNumber(59) + ":" + Commons.I18n.formatNumber(59)
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: bindService()

  Timer {
    interval: 2000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.bindService()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    active: root.recording
    dimmed: root.service === null
    labelText: root.showTimer ? root.elapsedText : ""
    // Widen the slot for the timer, sized for the widest it gets ("59:59") so
    // the bar does not shift as the seconds tick.
    slotSize: Style.bar.iconSlot + (root.showTimer ? Math.ceil(timerMetrics.width) + Style.space(4) : 0)
    tooltipText: !root.service ? "" : (root.recording ? root.service.stopTooltip : root.service.startTooltip)
    iconComponent: Component {
      Item {
        ClipIcon {
          x: (parent.width - width) / 2
          y: (parent.height - height) / 2
          iconSize: button.visualIconSize
          color: button.active && button.useActiveColor ? button.activeColor : button.foreground
          live: root.recording
        }
      }
    }
    onPressed: function(code) {
      if (!root.service) return
      if (code === Qt.RightButton) root.service.openFolder()
      else if (code === Qt.LeftButton) root.service.toggle()
    }
  }
}
