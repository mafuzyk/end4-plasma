pragma Singleton

import QtQuick
import Quickshell
import qs.services
import "monitorSelection.js" as Shared

/**
 * Backend-agnostic monitor source for settings selectors.
 *
 * WM.monitors resolves to the active compositor backend (Hyprland, Niri or
 * KWin). On KWin the names and sizes come from Quickshell.screens; bridge
 * outputs only supply position when they are present, so an empty
 * KWinBridge.outputs list still yields the real connected screens.
 */
Singleton {
    id: root

    readonly property var connectedNames: {
        const monitors = WM.monitors ?? [];
        const names = [];
        for (let i = 0; i < monitors.length; i++) {
            const name = monitors[i]?.name;
            if (typeof name === "string" && name.length > 0 && !names.includes(name))
                names.push(name);
        }
        return names;
    }

    function namesFor(savedScreenList) {
        return Shared.namesFor(root.connectedNames, savedScreenList);
    }

    function visible(savedScreenList) {
        return Shared.visible(root.connectedNames, savedScreenList);
    }

    function isSelected(savedScreenList, name) {
        return Shared.isSelected(savedScreenList, name);
    }

    function toggle(savedScreenList, name) {
        return Shared.toggle(root.connectedNames, savedScreenList, name);
    }
}
