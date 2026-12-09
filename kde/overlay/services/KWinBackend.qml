pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import qs.services
import "kwinFullscreen.js" as KWinWindows

/**
 * KDE Plasma / KWin backend for the end4-pC shell.
 *
 * Mirrors the NiriBackend contract (see services/WM.qml) so the generic,
 * non-Hyprland UI paths work unchanged. State comes from KWinBridge, which is
 * fed by the end4-pc-bridge KWin script.
 */
Scope {
    id: root

    readonly property int activeDesktop: KWinBridge.activeDesktopIndex

    // Monitor names and sizes always come from Quickshell.screens. The bridge
    // outputs are optional and only override x/y for a matching name; on KWin
    // virtual sessions KWinBridge.outputs is legitimately empty.
    readonly property var monitors: {
        const screens = Quickshell.screens ?? [];
        return screens.map(screen => {
            const output = KWinBridge.outputs.find(o => o.name === screen.name) ?? null;
            const x = output?.x ?? screen.x;
            const y = output?.y ?? screen.y;
            // The bridge carries KWin's exact fractional scale. Qt rounds
            // QScreen::devicePixelRatio, so 1.25 would become 2 without it.
            const scale = Number(output?.scale ?? screen.devicePixelRatio ?? 1) || 1;
            return {
                name: screen.name,
                id: screen.name,
                make: "",
                model: screen.model ?? "",
                x: x,
                y: y,
                width: screen.width,
                height: screen.height,
                scale: scale,
                transform: 0,
                reserved: [
                    output?.reservedLeft ?? 0,
                    output?.reservedTop ?? 0,
                    output?.reservedRight ?? 0,
                    output?.reservedBottom ?? 0
                ],
                activeWorkspace: {
                    id: root.activeDesktop,
                    name: `Desktop ${root.activeDesktop}`
                },
                logical: {
                    x: x,
                    y: y,
                    width: screen.width,
                    height: screen.height,
                    scale: scale
                }
            };
        });
    }

    // Kept independent of KWinBridge.activeWindowId: `focused` is a live
    // accessor, so a focus move updates consumers without remapping the list.
    readonly property var windowList: KWinBridge.windows.map(window => {
        const entry = {
            id: window.id,
            address: window.id,
            title: window.title ?? "",
            appId: window.class ?? "",
            class: window.class ?? "",
            workspaceId: window.desktopIndex,
            output: window.output ?? "",
            width: window.width ?? 0,
            height: window.height ?? 0,
            x: window.x ?? 0,
            y: window.y ?? 0,
            fullscreen: window.fullscreen ?? false,
            sticky: window.sticky ?? false,
            minimized: window.minimized ?? false,
            stackOrder: window.stackOrder ?? 0,
            floating: false
        };
        Object.defineProperty(entry, "focused", {
            enumerable: true,
            get: () => window.id === KWinBridge.activeWindowId
        });
        return entry;
    })

    readonly property var workspaces: {
        const outputs = root.monitors.length > 0 ? root.monitors.map(m => m.name) : [""];
        const list = [];
        for (const desktop of KWinBridge.desktops) {
            for (const output of outputs) {
                list.push({
                    id: desktop.index,
                    idx: desktop.index,
                    name: desktop.name ?? `Desktop ${desktop.index}`,
                    output: output,
                    is_active: desktop.index === root.activeDesktop,
                    is_focused: desktop.index === root.activeDesktop
                });
            }
        }
        return list;
    }

    readonly property var workspaceById: {
        const map = ({});
        for (const workspace of root.workspaces) {
            if (map[workspace.id] === undefined)
                map[workspace.id] = workspace;
        }
        return map;
    }

    readonly property var activeWorkspace: root.workspaces.find(workspace => workspace.output === KWinBridge.activeOutput && workspace.idx === root.activeDesktop) ?? root.workspaces.find(workspace => workspace.idx === root.activeDesktop) ?? null

    readonly property var focusedMonitor: root.monitors.find(monitor => monitor.name === KWinBridge.activeOutput) ?? root.monitors[0] ?? null

    function switchWorkspaceRelative(direction) {
        KWinBridge.sendCommand("desktopDelta", {
            delta: direction === "next" ? 1 : -1
        });
    }

    function focusWindow(id) {
        KWinBridge.sendCommand("focusWindow", {
            id: id
        });
    }

    function closeWindow(id) {
        KWinBridge.sendCommand("closeWindow", {
            id: id
        });
    }

    function switchWorkspace(id) {
        KWinBridge.sendCommand("switchDesktop", {
            index: Number(id)
        });
    }

    function moveWindowToWorkspace(id, wsId) {
        KWinBridge.sendCommand("moveWindowToDesktop", {
            id: id,
            index: Number(wsId)
        });
    }

    function moveActiveWindowToWorkspace(wsId) {
        KWinBridge.sendCommand("moveActiveWindowToDesktop", {
            index: Number(wsId)
        });
    }

    function moveWindowToPosition(id, x, y) {
        KWinBridge.sendCommand("moveWindowToPosition", {
            id: id,
            x: Math.round(x),
            y: Math.round(y)
        });
    }

    function toggleFullscreen(id) {
        KWinBridge.sendCommand("toggleFullscreen", {
            id: id
        });
    }

    function minimizeWindow(id) {
        KWinBridge.sendCommand("minimizeWindow", {
            id: id
        });
    }

    function maximizeWindow(id) {
        KWinBridge.sendCommand("maximizeWindow", {
            id: id
        });
    }

    function monitorFor(screen) {
        if (!screen)
            return null;
        return root.monitors.find(monitor => monitor.name === screen.name) ?? null;
    }

    function activeWorkspaceForMonitor(monitorName) {
        if (!monitorName)
            return null;
        return root.workspaces.find(workspace => workspace.output === monitorName && workspace.is_active) ?? null;
    }

    function barWindowForMonitor(monitorName: string): var {
        return KWinWindows.barWindow(root.windowList, root.activeWorkspaceForMonitor(monitorName), KWinBridge.activeWindowId);
    }

    function fullscreenOnMonitor(monitorName) {
        return KWinWindows.fullscreenOnMonitor(root.windowList, root.workspaces, monitorName);
    }

    function monitorGeometry(screen) {
        const monitor = root.monitors.find(m => m.name === screen?.name);
        if (!monitor)
            return {
                x: 0,
                y: 0,
                scale: 1
            };
        return {
            x: monitor.logical.x,
            y: monitor.logical.y,
            scale: monitor.logical.scale
        };
    }

    /**
     * Compatibility shim for call sites that still speak Hyprland dispatch.
     * Understands the subset end4-pC uses: workspace focus, window focus,
     * close, move-to-workspace, move-to-position and relative workspace moves.
     */
    function dispatch(command) {
        if (!command)
            return;
        const text = String(command);
        let match;

        match = text.match(/hl\.dsp\.window\.close\(\{[^}]*window\s*=\s*"address:([^"]+)"/);
        if (match)
            return root.closeWindow(match[1]);

        match = text.match(/hl\.dsp\.focus\(\{[^}]*window\s*=\s*"address:([^"]+)"/);
        if (match)
            return root.focusWindow(match[1]);

        match = text.match(/hl\.dsp\.window\.move\(\{[^}]*workspace\s*=\s*([0-9]+)[^}]*window\s*=\s*"address:([^"]+)"/);
        if (match)
            return root.moveWindowToWorkspace(match[2], Number(match[1]));

        match = text.match(/hl\.dsp\.window\.move\(\{[^}]*x\s*=\s*"?([0-9.]+)"?[^}]*y\s*=\s*"?([0-9.]+)"?[^}]*window\s*=\s*"address:([^"]+)"/);
        if (match)
            return root.moveWindowToPosition(match[3], parseFloat(match[1]), parseFloat(match[2]));

        match = text.match(/workspace\s+r([+-])([0-9]+)/) ?? text.match(/workspace\s*=\s*"r([+-])([0-9]+)"/);
        if (match) {
            const steps = parseInt(match[2]) * (match[1] === "+" ? 1 : -1);
            return KWinBridge.sendCommand("desktopDelta", {
                delta: steps
            });
        }

        match = text.match(/hl\.dsp\.focus\(\{\s*workspace\s*=\s*([0-9]+)/);
        if (match)
            return root.switchWorkspace(Number(match[1]));

        // hl.config(...) and anything else has no KWin equivalent.
    }
}
