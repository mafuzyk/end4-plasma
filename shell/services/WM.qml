pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    readonly property string compositor: detectCompositor()
    // The screen frame is a Hyprland gap decoration; KWin has no outer gap.
    readonly property bool supportsFrame: compositor === "hyprland"
    property QtObject backend: null

    function switchWorkspaceRelative(direction) { backend?.switchWorkspaceRelative(direction) }

    function detectCompositor() {
        const desktop = (Quickshell.env("XDG_CURRENT_DESKTOP") ?? "").toLowerCase();
        const session = (Quickshell.env("XDG_SESSION_DESKTOP") ?? "").toLowerCase();
        const combined = desktop + " " + session;

        if (combined.includes("hyprland")) return "hyprland";
        if (combined.includes("niri")) return "niri";
        if (combined.includes("sway")) return "sway";
        if (combined.includes("mango")) return "mango";
        if (combined.includes("kde") || combined.includes("plasma")) return "kwin";
        return "unknown";
    }

    Component { id: hyprlandComp; HyprlandBackend {} }
    Component { id: niriComp; NiriBackend {} }
    Component { id: kwinComp; KWinBackend {} }
    // Component { id: swayComp; SwayBackend {} }
    // Component { id: mangoComp; MangoBackend {} }

    Component.onCompleted: {
        switch (root.compositor) {
        case "hyprland": backend = hyprlandComp.createObject(root); break;
        case "niri":     backend = niriComp.createObject(root); break;
        case "kwin":     backend = kwinComp.createObject(root); break;
        // case "sway":  backend = swayComp.createObject(root); break;
        // case "mango": backend = mangoComp.createObject(root); break;
        default:
            console.log("[WM] Unknown compositor: " + root.compositor + ", falling back to Hyprland backend");
            backend = hyprlandComp.createObject(root);
        }
    }

    // Proxies
    readonly property var windowList: backend?.windowList ?? []
    readonly property var workspaces: backend?.workspaces ?? []
    readonly property var workspaceById: backend?.workspaceById ?? ({})
    readonly property var activeWorkspace: backend?.activeWorkspace ?? null
    readonly property var monitors: backend?.monitors ?? []
    readonly property var focusedMonitor: backend?.focusedMonitor ?? null
    // Focused output name as a plain string; empty when the backend does not
    // report one (e.g. KWin with an unknown active output).
    readonly property string focusedMonitorName: backend?.focusedMonitor?.name ?? ""

    function focusWindow(id) { backend?.focusWindow(id) }
    function closeWindow(id) { backend?.closeWindow(id) }
    function switchWorkspace(id) { backend?.switchWorkspace(id) }
    function moveWindowToWorkspace(id, wsId) { backend?.moveWindowToWorkspace(id, wsId) }
    function moveActiveWindowToWorkspace(wsId) { backend?.moveActiveWindowToWorkspace?.(wsId) }
    function moveWindowToPosition(id, x, y) { backend?.moveWindowToPosition(id, x, y) }
    function toggleFullscreen(id) { backend?.toggleFullscreen(id) }
    function minimizeWindow(id) { backend?.minimizeWindow(id) }
    function maximizeWindow(id) { backend?.maximizeWindow(id) }
    function dispatch(command) { backend?.dispatch(command) }
    function monitorFor(screen) { return backend?.monitorFor(screen) ?? null }
    function activeWorkspaceForMonitor(monitorName) { return backend?.activeWorkspaceForMonitor(monitorName) ?? null }
    function barWindowForMonitor(monitorName: string): var {
        if (compositor === "kwin")
            return backend?.barWindowForMonitor(monitorName) ?? null;
        return backend?.biggestWindowForWorkspace(activeWorkspaceForMonitor(monitorName)?.id ?? 1) ?? null;
    }
    function fullscreenOnMonitor(monitorName) { return backend?.fullscreenOnMonitor(monitorName) ?? false }
    function monitorGeometry(screen) { return backend?.monitorGeometry(screen) ?? { x: 0, y: 0, scale: 1 } }
}
