pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services

/**
 * Provides access to some Hyprland data not available in Quickshell.Hyprland.
 */
Singleton {
    id: root
    property var windowList: []
    property var addresses: []
    property var windowByAddress: ({})
    property var workspaces: []
    property var workspaceIds: []
    property var workspaceById: ({})
    property var activeWorkspace: null
    property var monitors: []
    property var layers: ({})

    // Convenient stuff

    function toplevelsForWorkspace(workspace) {
        return ToplevelManager.toplevels.values.filter(toplevel => {
            const address = `0x${toplevel.HyprlandToplevel?.address}`;
            var win = HyprlandData.windowByAddress[address];
            return win?.workspace?.id === workspace;
        })
    }

    function hyprlandClientsForWorkspace(workspace) {
        return root.windowList.filter(win => win.workspace.id === workspace);
    }

    function clientForToplevel(toplevel) {
        if (!toplevel || !toplevel.HyprlandToplevel) {
            return null;
        }
        const address = `0x${toplevel?.HyprlandToplevel?.address}`;
        return root.windowByAddress[address];
    }

    // Internals

    property bool _pendingClients: false
    property bool _pendingMonitors: false
    property bool _pendingLayers: false
    property bool _pendingWorkspaces: false

    Timer {
        id: eventDebounceTimer
        interval: 60
        repeat: false
        onTriggered: {
            if (WM.compositor !== "hyprland") return;
            if (root._pendingClients) {
                getClients.running = false;
                getClients.running = true;
                root._pendingClients = false;
            }
            if (root._pendingMonitors) {
                getMonitors.running = false;
                getMonitors.running = true;
                root._pendingMonitors = false;
            }
            if (root._pendingLayers) {
                getLayers.running = false;
                getLayers.running = true;
                root._pendingLayers = false;
            }
            if (root._pendingWorkspaces) {
                getWorkspaces.running = false;
                getWorkspaces.running = true;
                getActiveWorkspace.running = false;
                getActiveWorkspace.running = true;
                root._pendingWorkspaces = false;
            }
        }
    }

    function queueUpdate(clients = false, workspaces = false, monitors = false, layers = false) {
        if (WM.compositor !== "hyprland") return;
        if (clients) root._pendingClients = true;
        if (workspaces) root._pendingWorkspaces = true;
        if (monitors) root._pendingMonitors = true;
        if (layers) root._pendingLayers = true;
        eventDebounceTimer.restart();
    }

    function updateWindowList() {
        queueUpdate(true, false, false, false);
    }

    function updateLayers() {
        queueUpdate(false, false, false, true);
    }

    function updateMonitors() {
        queueUpdate(false, false, true, false);
    }

    function updateWorkspaces() {
        queueUpdate(false, true, false, false);
    }

    function updateAll() {
        queueUpdate(true, true, true, true);
    }

    function biggestWindowForWorkspace(workspaceId) {
        const windowsInThisWorkspace = HyprlandData.windowList.filter(w => w.workspace.id == workspaceId);
        return windowsInThisWorkspace.reduce((maxWin, win) => {
            const maxArea = (maxWin?.size?.[0] ?? 0) * (maxWin?.size?.[1] ?? 0);
            const winArea = (win?.size?.[0] ?? 0) * (win?.size?.[1] ?? 0);
            return winArea > maxArea ? win : maxWin;
        }, null);
    }

    Component.onCompleted: {
        if (WM.compositor === "hyprland") {
            getClients.running = true;
            getMonitors.running = true;
            getLayers.running = true;
            getWorkspaces.running = true;
            getActiveWorkspace.running = true;
        } else if (WM.compositor === "kwin") {
            root.applyKWinState();
        }
    }

    Connections {
        target: Hyprland
        enabled: WM.compositor === "hyprland"

        function onRawEvent(event) {
            const name = event.name;
            if (["openlayer", "closelayer", "screencast", "submap", "activelayout"].includes(name)) return;

            if (name.startsWith("workspace") || name.startsWith("createworkspace") || name.startsWith("destroyworkspace") || name.startsWith("moveworkspace") || name === "renameworkspace") {
                root.queueUpdate(false, true, false, false);
            } else if (name.startsWith("activespecial")) {
                root.queueUpdate(false, true, true, false);
            } else if (name.startsWith("openwindow") || name.startsWith("closewindow") || name.startsWith("movewindow")) {
                root.queueUpdate(true, true, false, false);
            } else if (name.startsWith("window") || name.startsWith("activewindow") || name === "fullscreen" || name === "changefloatingmode" || name === "pin" || name === "urgent" || name === "minimize") {
                root.queueUpdate(true, false, false, false);
            } else if (name.startsWith("monitor") || name === "focusedmon") {
                root.queueUpdate(false, true, true, false);
            } else {
                root.queueUpdate(true, true, false, false);
            }
        }
    }

    Process {
        id: getClients
        command: ["hyprctl", "clients", "-j"]
        stdout: StdioCollector {
            id: clientsCollector
            onStreamFinished: {
                try {
                    root.windowList = JSON.parse(clientsCollector.text);
                    let tempWinByAddress = {};
                    for (var i = 0; i < root.windowList.length; ++i) {
                        var win = root.windowList[i];
                        tempWinByAddress[win.address] = win;
                    }
                    root.windowByAddress = tempWinByAddress;
                    root.addresses = root.windowList.map(win => win.address);
                } catch (e) {
                    console.error("[HyprlandData] Failed to parse clients:", e);
                }
            }
        }
    }

    Process {
        id: getMonitors
        command: ["hyprctl", "monitors", "-j"]
        stdout: StdioCollector {
            id: monitorsCollector
            onStreamFinished: {
                try {
                    root.monitors = JSON.parse(monitorsCollector.text);
                } catch (e) {
                    console.error("[HyprlandData] Failed to parse monitors:", e);
                }
            }
        }
    }

    Process {
        id: getLayers
        command: ["hyprctl", "layers", "-j"]
        stdout: StdioCollector {
            id: layersCollector
            onStreamFinished: {
                try {
                    root.layers = JSON.parse(layersCollector.text);
                } catch (e) {
                    console.error("[HyprlandData] Failed to parse layers:", e);
                }
            }
        }
    }

    Process {
        id: getWorkspaces
        command: ["hyprctl", "workspaces", "-j"]
        stdout: StdioCollector {
            id: workspacesCollector
            onStreamFinished: {
                try {
                    var rawWorkspaces = JSON.parse(workspacesCollector.text);
                    root.workspaces = rawWorkspaces.filter(ws => ws.id >= 1 && ws.id <= 100);
                    let tempWorkspaceById = {};
                    for (var i = 0; i < root.workspaces.length; ++i) {
                        var ws = root.workspaces[i];
                        tempWorkspaceById[ws.id] = ws;
                    }
                    root.workspaceById = tempWorkspaceById;
                    root.workspaceIds = root.workspaces.map(ws => ws.id);
                } catch (e) {
                    console.error("[HyprlandData] Failed to parse workspaces:", e);
                }
            }
        }
    }

    Process {
        id: getActiveWorkspace
        command: ["hyprctl", "activeworkspace", "-j"]
        stdout: StdioCollector {
            id: activeWorkspaceCollector
            onStreamFinished: {
                try {
                    root.activeWorkspace = JSON.parse(activeWorkspaceCollector.text);
                } catch (e) {
                    console.error("[HyprlandData] Failed to parse active workspace:", e);
                }
            }
        }
    }

    // ---- KWin provider -------------------------------------------------
    // Keeps the Hyprland-shaped API above working on Plasma/KWin.

    function applyKWinState() {
        if (WM.compositor !== "kwin")
            return;

        const wins = (WM.windowList ?? []).map(window => ({
            address: window.address,
            at: [window.x ?? 0, window.y ?? 0],
            size: [window.width ?? 0, window.height ?? 0],
            workspace: { id: window.workspaceId ?? 1 },
            class: window.appId ?? "",
            title: window.title ?? "",
            monitor: window.output ?? "",
            floating: false,
            fullscreen: window.fullscreen ?? false,
            minimized: window.minimized ?? false
        }));

        root.windowList = wins;
        root.addresses = wins.map(window => window.address);

        const byAddress = ({});
        for (const window of wins)
            byAddress[window.address] = window;
        root.windowByAddress = byAddress;

        root.monitors = (WM.monitors ?? []).map(monitor => ({
            id: monitor.id ?? monitor.name,
            name: monitor.name,
            x: monitor.x ?? 0,
            y: monitor.y ?? 0,
            width: monitor.width ?? 0,
            height: monitor.height ?? 0,
            scale: monitor.scale ?? 1,
            transform: 0,
            reserved: [0, 0, 0, 0],
            activeWorkspace: { id: WM.activeDesktop }
        }));

        root.workspaces = (WM.workspaces ?? []).filter((workspace, index, list) => list.findIndex(other => other.id === workspace.id && other.output === workspace.output) === index).map(workspace => ({
            id: workspace.id,
            name: workspace.name,
            monitor: { name: workspace.output },
            windows: wins.filter(window => window.workspace.id === workspace.id).length,
            hasfullscreen: wins.some(window => window.workspace.id === workspace.id && window.fullscreen)
        }));
        root.workspaceIds = root.workspaces.map(workspace => workspace.id);

        const byWorkspace = ({});
        for (const workspace of root.workspaces)
            byWorkspace[workspace.id] = workspace;
        root.workspaceById = byWorkspace;

        root.activeWorkspace = { id: WM.activeDesktop };
        root.layers = ({});
    }

    Connections {
        target: WM
        function onWindowListChanged() { root.applyKWinState() }
        function onMonitorsChanged() { root.applyKWinState() }
        function onWorkspacesChanged() { root.applyKWinState() }
        function onActiveWorkspaceChanged() { root.applyKWinState() }
    }
}