import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The bar icon. Left or middle click toggles Grab's popup; while a download
// is running the label shows its percent and the button stays highlighted.
BarWidget {
  id: root
  moduleName: "ahmad.grab"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property var panel: panelLoader.item
  readonly property bool downloading: panel ? panel.downloading === true : false
  readonly property real percent: panel ? panel.percent : 0
  readonly property int activeCount: panel ? panel.activeCount : 0

  // Shape contract for shell.summon/hide/toggle routing: the bar looks for
  // open, close and opened on the bar-widget root.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false

  function open() {
    if (panelLoader.item && panelLoader.item.open) panelLoader.item.open()
  }

  function close() {
    if (panelLoader.item && panelLoader.item.close) panelLoader.item.close()
  }

  function togglePanel() {
    if (panelLoader.item && panelLoader.item.toggle) panelLoader.item.toggle()
  }

  // Forwarded so this widget can stand in for the panel as the bar's popout
  // identity, the same way the clock and weather widgets do.
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    target.bar = root.bar
    target.settings = root.settings
    target.anchorItem = button
    target.hostWidget = root
  }

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  ShellIpc {
    target: "ahmad.grab"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // A vertical bar has only the icon's width, so the percentage stays in
    // the tooltip there; the horizontal bar shows it beside the glyph.
    text: root.downloading && !root.vertical
          ? " " + strings.t("panel.percent").arg(Commons.I18n.formatNumber(Math.round(root.percent)))
          : ""
    active: root.downloading
    tooltipText: root.downloading
                 ? (root.activeCount > 1
                    ? strings.t("bar.downloadingMany").arg(Commons.I18n.formatNumber(Math.round(root.percent))).arg(root.activeCount)
                    : strings.t("bar.downloading").arg(Commons.I18n.formatNumber(Math.round(root.percent))))
                 : strings.t("bar.tooltip")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton || mouseButton === Qt.MiddleButton) root.togglePanel()
    }
  }
}
