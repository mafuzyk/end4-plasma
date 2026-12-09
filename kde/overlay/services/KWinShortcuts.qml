pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import qs
import qs.services
import qs.modules.common.functions

/**
 * Translates KWin global shortcuts (registered by the end4-pc-bridge KWin
 * script) into shell state. KDE keeps ownership of the keybindings, so users
 * can rebind them in System Settings -> Shortcuts -> KWin.
 */
Singleton {
    id: root

    Connections {
        target: KWinBridge

        function onShortcutPressed(name) {
            console.log("[KWinShortcuts] " + name);
            switch (name) {
            case "overview":
                GlobalStates.overviewOpen = !GlobalStates.overviewOpen;
                break;
            case "launcher":
                GlobalStates.overviewOpen = !GlobalStates.overviewOpen;
                break;
            case "sidebar-left":
                GlobalStates.sidebarLeftOpen = !GlobalStates.sidebarLeftOpen;
                break;
            case "sidebar-right":
                GlobalStates.sidebarRightOpen = !GlobalStates.sidebarRightOpen;
                break;
            case "settings":
                GlobalStates.settingsOpen = !GlobalStates.settingsOpen;
                break;
            case "screenshot":
                Quickshell.execDetached(["qs", "-c", "end4-pC", "ipc", "call", "region", "screenshot"]);
                break;
            case "clipboard":
                Quickshell.execDetached(["qs", "-c", "end4-pC", "ipc", "call", "search", "clipboardToggle"]);
                break;
            case "lock":
                Session.lock();
                break;
            }
        }
    }
}
