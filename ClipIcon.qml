import QtQuick
import qs.Commons

// The plugin's own mark: a short waveform held between a pair of clip
// markers, the in and out brackets of an editor's timeline.
//
// It is laid out on whole pixels (an 11 x 12 grid at the default 12px icon
// size) and drawn at the size the bar shows it, so the 1px strokes stay sharp
// instead of being scaled and blurred together. While `live` is set, the
// waveform moves.
Item {
  id: root

  property real iconSize: 12
  property color color: "white"
  property bool live: false

  // One grid unit in pixels, and the icon's whole-pixel height and width.
  readonly property int p: Math.max(1, Math.round(iconSize / 12))
  readonly property int h: Math.max(12, Math.round(iconSize))
  readonly property int w: 11 * p
  readonly property bool animate: live && Style.duration(100) > 0

  width: w
  height: h
  implicitWidth: w
  implicitHeight: h

  // Clip markers: [ on the left, ] on the right.
  Repeater {
    model: [0, 1]
    delegate: Item {
      required property int modelData
      readonly property bool isRight: modelData === 1
      x: isRight ? root.w - width : 0
      width: 3 * root.p
      height: root.h

      Rectangle {
        x: parent.isRight ? parent.width - width : 0
        width: root.p
        height: parent.height
        color: root.color
      }
      Rectangle { width: parent.width; height: root.p; color: root.color }
      Rectangle { y: parent.height - height; width: parent.width; height: root.p; color: root.color }
    }
  }

  // Waveform: three bars with a one-unit gap between each and the markers.
  Repeater {
    model: [
      { col: 3, base: 0.34, period: 520 },
      { col: 5, base: 0.67, period: 380 },
      { col: 7, base: 0.5, period: 450 }
    ]
    delegate: Rectangle {
      id: barRect
      required property var modelData
      property real level: 1
      x: modelData.col * root.p
      width: root.p
      // Even heights keep each bar centered on whole pixels.
      height: Math.max(2 * root.p, 2 * Math.round(root.h * modelData.base * level / 2))
      y: Math.round((root.h - height) / 2)
      color: root.color

      // Constant motion while recording, so linear easing.
      SequentialAnimation on level {
        running: root.animate
        loops: Animation.Infinite
        NumberAnimation { to: 0.4; duration: Style.duration(barRect.modelData.period); easing.type: Easing.Linear }
        NumberAnimation { to: 1.4; duration: Style.duration(barRect.modelData.period); easing.type: Easing.Linear }
        NumberAnimation { to: 1; duration: Style.duration(barRect.modelData.period / 2); easing.type: Easing.Linear }
        onRunningChanged: if (!running) barRect.level = 1
      }
    }
  }
}
