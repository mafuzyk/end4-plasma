pragma ComponentBehavior: Bound

import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Widgets

/**
 * Tray item menu rendered as a Wayland popup anchored to the tray icon.
 * Used on compositors where layer-shell popups work (Hyprland).
 * On KWin use SysTrayMenuOverlay instead.
 */
PopupWindow {
    id: root
    required property QsMenuHandle trayItemMenuHandle
    property string trayItemId: ""
    property Item anchorItem: null

    signal menuClosed
    signal menuOpened(qsWindow: var) // Correct type is QsWindow, but QML does not like that

    function open() {
        root.visible = true;
        root.menuOpened(root);
    }

    function close() {
        root.visible = false;
        root.menuClosed();
    }

    visible: false
    color: "transparent"
    implicitWidth: menuContent.implicitWidth + Appearance.sizes.elevationMargin * 2
    implicitHeight: menuContent.implicitHeight + Appearance.sizes.elevationMargin * 2

    anchor {
        window: root.anchorItem?.QsWindow?.window ?? null
        item: root.anchorItem
        gravity: Config.options.bar.vertical
            ? (Config.options.bar.bottom ? Edges.Left : Edges.Right)
            : (Config.options.bar.bottom ? Edges.Top : Edges.Bottom)
        edges: Config.options.bar.vertical
            ? (Config.options.bar.bottom ? Edges.Left : Edges.Right)
            : (Config.options.bar.bottom ? Edges.Top : Edges.Bottom)
    }

    SysTrayMenuContent {
        id: menuContent
        anchors.centerIn: parent
        trayItemMenuHandle: root.trayItemMenuHandle
        trayItemId: root.trayItemId
        onDismiss: root.close()
    }
}
