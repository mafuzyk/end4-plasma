pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Wayland
import qs
import qs.modules.common

/**
 * Tray item menu rendered inside a full-screen overlay layer surface.
 *
 * KWin does not map or deliver input to xdg popups created from the
 * layer-shell bar (see the virtual KWin probe in the tray menu fix), and the
 * native QMenu workaround is not clickable either. An overlay layer surface is
 * a real top-level surface, so it maps above the bar and receives pointer
 * input. Used on KWin; Hyprland keeps SysTrayMenuPopup.
 */
PanelWindow {
    id: root
    required property QsMenuHandle trayItemMenuHandle
    property string trayItemId: ""
    property Item anchorItem: null

    signal menuClosed
    signal menuOpened(qsWindow: var) // Correct type is QsWindow, but QML does not like that

    function open() {
        // Mark the tray menu before mapping: KWin drops the active window as
        // soon as this surface takes focus, which would reveal the Dock.
        GlobalStates.setTrayMenuOpen(true);
        root.visible = true;
        root.menuOpened(root);
    }

    function close() {
        root.visible = false;
        GlobalStates.setTrayMenuOpen(false);
        root.menuClosed();
    }

    // Never leave the Dock guard stuck if this overlay is torn down unclosed.
    Component.onDestruction: GlobalStates.setTrayMenuOpen(false)

    visible: false
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "quickshell:tray-menu"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    readonly property var anchorWindow: root.anchorItem?.QsWindow?.window ?? null
    readonly property var anchorScreen: {
        if (!root.anchorWindow || !root.anchorWindow.screen)
            return null;
        return Quickshell.screens.find(screen => screen.name === root.anchorWindow.screen.name) ?? null;
    }
    screen: root.anchorScreen

    readonly property real menuMargin: 8
    readonly property real screenWidth: root.width > 0 ? root.width : (root.screen?.width ?? 0)
    readonly property real screenHeight: root.height > 0 ? root.height : (root.screen?.height ?? 0)

    // Layer-shell PanelWindows (both the bar and StyledPopup overflow bubbles)
    // have no real global position on Wayland, so mapToGlobal() reports (0, 0)
    // for the window origin. Derive the anchor window's screen origin from its
    // PanelWindow anchors and margins, then add the clicked item's window-local
    // coordinates so the menu opens right beside the clicked tray item (whether
    // pinned in the bar or inside the overflow popup).
    readonly property point anchorWindowOrigin: {
        const win = root.anchorWindow;
        if (!win)
            return Qt.point(0, 0);
        const a = win.anchors;
        const m = win.margins;
        let ox = 0;
        if (a && a.left)
            ox = m ? m.left : 0;
        else if (a && a.right)
            ox = root.screenWidth - win.width - (m ? m.right : 0);
        else
            ox = (root.screenWidth - win.width) / 2;

        let oy = 0;
        if (a && a.top)
            oy = m ? m.top : 0;
        else if (a && a.bottom)
            oy = root.screenHeight - win.height - (m ? m.bottom : 0);
        else
            oy = (root.screenHeight - win.height) / 2;

        return Qt.point(ox, oy);
    }

    readonly property rect anchorItemRect: {
        if (!root.anchorItem)
            return Qt.rect(0, 0, 0, 0);
        const localPos = root.anchorItem.mapToItem(null, 0, 0);
        return Qt.rect(
            root.anchorWindowOrigin.x + localPos.x,
            root.anchorWindowOrigin.y + localPos.y,
            root.anchorItem.width,
            root.anchorItem.height
        );
    }

    readonly property point menuPosition: {
        const margin = root.menuMargin;
        const menuWidth = menuContent.implicitWidth;
        const menuHeight = menuContent.implicitHeight;
        const rect = root.anchorItemRect;
        const sw = root.screenWidth;
        const sh = root.screenHeight;

        let x = rect.x + rect.width + 4;
        let y = rect.y + rect.height + 4;

        if (Config.options.bar.vertical) {
            x = !Config.options.bar.bottom
                ? rect.x + rect.width + margin
                : rect.x - menuWidth - margin;
            y = rect.y;
        } else {
            if (x + menuWidth > sw - margin)
                x = rect.x - menuWidth - 4;
            if (y + menuHeight > sh - margin)
                y = rect.y - menuHeight - 4;
        }

        x = Math.max(margin, Math.min(x, sw - menuWidth - margin));
        y = Math.max(margin, Math.min(y, sh - menuHeight - margin));
        return Qt.point(x, y);
    }

    // Catches clicks outside the menu.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onClicked: root.close()
    }

    Item {
        anchors.fill: parent
        focus: true

        Keys.onPressed: event => {
            if (event.key === Qt.Key_Escape) {
                root.close();
                event.accepted = true;
            }
        }
    }

    SysTrayMenuContent {
        id: menuContent
        x: root.menuPosition.x
        y: root.menuPosition.y
        trayItemMenuHandle: root.trayItemMenuHandle
        trayItemId: root.trayItemId
        onDismiss: root.close()
    }
}
