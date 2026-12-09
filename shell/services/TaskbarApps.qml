pragma Singleton

import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Wayland

Singleton {
    id: root

    function isPinned(appId) {
        return Config.options.dock.pinnedApps.indexOf(appId) !== -1;
    }

    function togglePin(appId) {
        if (root.isPinned(appId)) {
            Config.options.dock.pinnedApps = Config.options.dock.pinnedApps.filter(id => id !== appId)
        } else {
            Config.options.dock.pinnedApps = Config.options.dock.pinnedApps.concat([appId])
        }
    }

    // Quickshell surfaces (settings, tooltips, previews) use the classes
    // "quickshell" or "org.quickshell". The tooltip window sets
    // skipTaskbar=false, so it can otherwise enter the dock and resize it
    // while the pointer is over an item.
    readonly property var shellSurface: /^(?:org\.)?quickshell(?:[.:].*)?$/i

    Component.onCompleted: {
        const pinned = Config.options?.dock.pinnedApps ?? [];
        const filtered = pinned.filter(appId => !root.shellSurface.test(appId));
        if (filtered.length !== pinned.length) Config.options.dock.pinnedApps = filtered;
    }

    property list<var> apps: {
        var map = new Map();

        // Pinned apps
        const pinnedApps = Config.options?.dock.pinnedApps ?? [];
        for (const appId of pinnedApps) {
            if (root.shellSurface.test(appId)) continue;
            if (!map.has(appId.toLowerCase())) map.set(appId.toLowerCase(), ({
                pinned: true,
                toplevels: []
            }));
        }

        // Separator
        if (pinnedApps.length > 0) {
            map.set("SEPARATOR", { pinned: false, toplevels: [] });
        }

        // Ignored apps
        const ignoredRegexStrings = Config.options?.dock.ignoredAppRegexes ?? [];
        const ignoredRegexes = ignoredRegexStrings.map(pattern => new RegExp(pattern, "i"));
        // Open windows. KWin does not expose wlr-foreign-toplevel, so the
        // bridge snapshot is the source of truth there.
        const toplevels = WM.compositor === "kwin"
            ? WM.windowList.filter(window => !root.shellSurface.test(window.appId ?? "")).map(window => ({
                id: window.id ?? "",
                appId: window.appId ?? "",
                title: window.title ?? "",
                width: window.width ?? 0,
                height: window.height ?? 0,
                activated: window.focused === true,
                activate: () => WM.focusWindow(window.id),
                close: () => WM.closeWindow(window.id)
            }))
            : ToplevelManager.toplevels.values;
        for (const toplevel of toplevels) {
            const appId = (toplevel.appId ?? "").toLowerCase();
            if (appId === "" || ignoredRegexes.some(re => re.test(appId))) continue;
            if (!map.has(appId)) map.set(appId, ({
                pinned: false,
                toplevels: []
            }));
            map.get(appId).toplevels.push(toplevel);
        }

        var values = [];

        // Plain JS entries: the dock consumers only read appId/pinned/toplevels,
        // so rebuilding the list must not instantiate QML objects. The previous
        // Component.createObject(null, ...) allocation churn is gone.
        for (const [key, value] of map) {
            values.push({
                appId: key,
                toplevels: value.toplevels,
                pinned: value.pinned
            });
        }

        return values;
    }
}