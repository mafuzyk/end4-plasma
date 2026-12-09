import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.services

/**
 * Drop-in replacement for HyprlandFocusGrab that also works on KWin.
 *
 * Hyprland uses the native pointer grab. KWin has no equivalent, so on KWin
 * the grab registers itself as a dismissable surface on GlobalFocusGrab and
 * closes when an application window is activated or the wallpaper is clicked.
 */
Item {
    id: root

    property bool active: false
    property var windows: []
    signal cleared()

    function sync() {
        if (WM.compositor !== "kwin")
            return;
        if (root.active)
            GlobalFocusGrab.addDismissable(root);
        else
            GlobalFocusGrab.removeDismissable(root);
    }

    onActiveChanged: sync()
    Component.onCompleted: sync()
    Component.onDestruction: GlobalFocusGrab.removeDismissable(root)

    Loader {
        active: WM.compositor === "hyprland"

        sourceComponent: HyprlandFocusGrab {
            active: root.active
            windows: root.windows
            onCleared: root.cleared()
        }
    }

    Connections {
        target: GlobalFocusGrab
        enabled: WM.compositor === "kwin"

        function onDismissed() {
            if (!root.active)
                return;
            // Mirror HyprlandFocusGrab: deactivate before signalling, so
            // callbacks gated on `active` see the dismissed state.
            root.active = false;
            root.cleared();
        }
    }
}
