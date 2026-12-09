pragma ComponentBehavior: Bound

import qs.services
import QtQuick
import Quickshell

/**
 * Tray item menu. Dispatches to the popup implementation on compositors with
 * working layer-shell popups (Hyprland) and to the overlay implementation on
 * KWin, where popups created from the bar do not map or receive input.
 */
Item {
    id: root
    required property QsMenuHandle trayItemMenuHandle
    property string trayItemId: ""
    property Item anchorItem: null

    signal menuClosed
    signal menuOpened(qsWindow: var) // Correct type is QsWindow, but QML does not like that

    function open() {
        if (WM.compositor === "kwin")
            overlayLoader.active = true;
        else
            popupLoader.active = true;
    }

    function close() {
        if (popupLoader.item)
            popupLoader.item.close();
        if (overlayLoader.item)
            overlayLoader.item.close();
    }

    Loader {
        id: popupLoader
        active: false
        sourceComponent: SysTrayMenuPopup {
            trayItemMenuHandle: root.trayItemMenuHandle
            trayItemId: root.trayItemId
            anchorItem: root.anchorItem
            Component.onCompleted: this.open()
            onMenuOpened: (window) => root.menuOpened(window)
            onMenuClosed: {
                root.menuClosed();
                popupLoader.active = false;
            }
        }
    }

    Loader {
        id: overlayLoader
        active: false
        sourceComponent: SysTrayMenuOverlay {
            trayItemMenuHandle: root.trayItemMenuHandle
            trayItemId: root.trayItemId
            anchorItem: root.anchorItem
            Component.onCompleted: this.open()
            onMenuOpened: (window) => root.menuOpened(window)
            onMenuClosed: {
                root.menuClosed();
                overlayLoader.active = false;
            }
        }
    }
}
