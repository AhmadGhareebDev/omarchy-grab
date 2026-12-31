import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// A two-handle range slider over the video's duration. Dragging or clicking
// the track moves the nearest handle; dragging a handle keeps it active.
// Keyboard: Up/Down switch between start and end, Left/Right move the active
// handle (Shift = 10s, Ctrl = 60s), Home/End jump to the ends. Other keys
// (Tab, Enter, Escape) are handed to keyHandler so the panel keeps its own
// field cycling and actions.
Item {
  id: root

  property real duration: 0
  property real startSeconds: 0
  property real endSeconds: 100
  property bool activeStart: true
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  property var keyHandler: null

  signal rangeChanged(real start, real end)

  readonly property real maxSecond: Math.max(0, Math.floor(Number(duration) || 0))
  readonly property real length: Math.max(0, endSeconds - startSeconds)
  readonly property bool whole: startSeconds <= 0.5 && endSeconds >= maxSecond - 0.5
  readonly property color mutedColor: Qt.darker(root.foreground, 1.5)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  implicitHeight: content.implicitHeight
  activeFocusOnTab: true
  focus: false

  Keys.onPressed: function(event) { root.handleKey(event) }

  function clamp(value, lo, hi) {
    return Math.max(lo, Math.min(hi, value))
  }

  function startFraction() {
    return maxSecond > 0 ? clamp(startSeconds / maxSecond, 0, 1) : 0
  }

  function endFraction() {
    return maxSecond > 0 ? clamp(endSeconds / maxSecond, 0, 1) : 1
  }

  function emitRange(startValue, endValue) {
    if (maxSecond <= 0) return
    var ns = clamp(Math.round(startValue), 0, maxSecond)
    var ne = clamp(Math.round(endValue), 0, maxSecond)
    var gap = maxSecond > 1 ? 1 : 0
    if (ne - ns < gap) {
      if (activeStart) ns = Math.max(0, ne - gap)
      else ne = Math.min(maxSecond, ns + gap)
    }
    if (ns === Math.round(startSeconds) && ne === Math.round(endSeconds)) return
    rangeChanged(ns, ne)
  }

  function nudge(direction, step) {
    if (activeStart) emitRange(startSeconds + direction * step, endSeconds)
    else emitRange(startSeconds, endSeconds + direction * step)
  }

  function handleKey(event) {
    if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
      activeStart = !activeStart
      event.accepted = true
      return
    }
    var key = Util.readingKey(event)
    if (key === Qt.Key_Left || key === Qt.Key_Right) {
      var direction = key === Qt.Key_Left ? -1 : 1
      var step = (event.modifiers & Qt.ControlModifier) ? 60
               : (event.modifiers & Qt.ShiftModifier) ? 10 : 1
      nudge(direction, step)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Home) {
      if (activeStart) emitRange(0, endSeconds)
      else emitRange(startSeconds, startSeconds)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_End) {
      if (activeStart) emitRange(endSeconds, endSeconds)
      else emitRange(startSeconds, maxSecond)
      event.accepted = true
      return
    }
    if (root.keyHandler) root.keyHandler(event)
  }

  Column {
    id: content
    width: parent.width
    spacing: Style.space(6)

    Item {
      width: parent.width
      height: Math.max(labelsRow.implicitHeight, resetButton.implicitHeight)

      Row {
        id: labelsRow
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(14)

        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.trimStartLabel").arg(Model.formatDuration(root.startSeconds))
          color: root.activeStart ? root.accent : root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: root.activeStart
          anchors.verticalCenter: parent.verticalCenter
          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              root.forceActiveFocus()
              root.activeStart = true
            }
          }
        }
        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.trimEndLabel").arg(Model.formatDuration(root.endSeconds))
          color: !root.activeStart ? root.accent : root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: !root.activeStart
          anchors.verticalCenter: parent.verticalCenter
          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              root.forceActiveFocus()
              root.activeStart = false
            }
          }
        }
        Text {
          textFormat: Text.PlainText
          text: root.whole
                ? strings.t("panel.trimWhole")
                : strings.t("panel.trimLength").arg(Model.formatDuration(root.length))
          color: root.mutedColor
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      Button {
        id: resetButton
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: strings.t("panel.trimReset")
        foreground: root.foreground
        accent: root.accent
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        horizontalPadding: Style.space(8)
        verticalPadding: Style.space(2)
        bordered: true
        enabled: !root.whole
        onClicked: {
          root.activeStart = true
          root.rangeChanged(0, root.maxSecond)
        }
      }
    }

    Item {
      id: trackArea
      width: parent.width
      height: Style.space(26)

      readonly property real handleWidth: Style.space(12)
      readonly property real usable: Math.max(0, width - handleWidth)

      function fractionForX(x) {
        return usable > 0 ? clamp((x - handleWidth / 2) / usable, 0, 1) : 0
      }

      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        x: trackArea.handleWidth / 2
        width: trackArea.usable
        height: Style.space(4)
        radius: height / 2
        color: Util.alpha(root.foreground, 0.18)
      }

      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        x: trackArea.handleWidth / 2 + root.startFraction() * trackArea.usable
        width: Math.max(0, (root.endFraction() - root.startFraction()) * trackArea.usable)
        height: Style.space(4)
        radius: height / 2
        color: root.accent
      }

      Rectangle {
        x: trackArea.handleWidth / 2 + root.startFraction() * trackArea.usable - width / 2
        anchors.verticalCenter: parent.verticalCenter
        width: trackArea.handleWidth
        height: Style.space(20)
        radius: Style.cornerRadius
        color: root.activeStart ? root.accent : root.foreground
        opacity: root.activeStart ? 1 : 0.8
      }

      Rectangle {
        x: trackArea.handleWidth / 2 + root.endFraction() * trackArea.usable - width / 2
        anchors.verticalCenter: parent.verticalCenter
        width: trackArea.handleWidth
        height: Style.space(20)
        radius: Style.cornerRadius
        color: !root.activeStart ? root.accent : root.foreground
        opacity: !root.activeStart ? 1 : 0.8
      }

      MouseArea {
        id: trackMouse
        anchors.fill: parent
        anchors.topMargin: -Style.space(6)
        anchors.bottomMargin: -Style.space(6)
        cursorShape: Qt.SizeHorCursor
        preventStealing: true
        onPressed: function(mouse) {
          root.forceActiveFocus()
          var startX = trackArea.handleWidth / 2 + root.startFraction() * trackArea.usable
          var endX = trackArea.handleWidth / 2 + root.endFraction() * trackArea.usable
          var nearStart = Math.abs(mouse.x - startX) <= Style.space(14)
          var nearEnd = Math.abs(mouse.x - endX) <= Style.space(14)
          if (nearStart && nearEnd) root.activeStart = (mouse.x <= (startX + endX) / 2)
          else if (nearStart) root.activeStart = true
          else if (nearEnd) root.activeStart = false
          else root.activeStart = (mouse.x < (startX + endX) / 2)
          applyMouse(mouse.x)
        }
        onPositionChanged: function(mouse) {
          if (pressed) applyMouse(mouse.x)
        }
        function applyMouse(x) {
          var seconds = trackArea.fractionForX(x) * root.maxSecond
          if (root.activeStart) root.emitRange(seconds, root.endSeconds)
          else root.emitRange(root.startSeconds, seconds)
        }
      }
    }

  }
}
