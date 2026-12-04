import QtQuick
import Quickshell
import qs.Commons as Commons
import qs.Ui

// Bar icon for Headphone EQ. Any click opens the presets; bypass is the switch
// in the panel, never a stray click on the bar. Dimmed while bypassed.
BarWidget {
  id: root
  moduleName: "stephen101.eq"

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  // Shape contract for shell.summon/hide/toggle routing.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  function open() { if (panelLoader.item) panelLoader.item.openFromHotkey() }
  function close() { if (panelLoader.item) panelLoader.item.close() }
  function togglePanel() { if (panelLoader.item) panelLoader.item.toggle() }
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false
  function closeForPopoutSwitch() { if (panelLoader.item) panelLoader.item.closeForPopoutSwitch() }

  readonly property var panel: panelLoader.item

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight
  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  // Taken off the bar for good, the EQ goes with it; a restart leaves it alone.
  Component.onDestruction: if (root.panel) Quickshell.execDetached(["python3", "-I", root.panel.backend, "cleanup-if-disabled"])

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

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰋍"
    // An unsaved edit or a blind test left open shows in the highlight colour.
    active: !!root.panel && (root.panel.unsaved || root.panel.listening)
    activeColor: Commons.Color.accent
    dimmed: !!root.panel && root.panel.ready && !root.panel.eqOn && !root.panel.unsaved
    tooltipText: !root.panel || !root.panel.ready || root.opened ? ""
      : root.panel.barTooltip
    onPressed: function(mouseButton) { root.togglePanel() }
  }
}
