pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Unix-socket client for the end4-kwin-bridge daemon.
 *
 * The daemon receives KWin state from the end4-pc-bridge KWin script over
 * D-Bus and relays it here as newline-delimited JSON. Commands travel back on
 * the same socket.
 */
Singleton {
    id: root

    readonly property string socketPath: (Quickshell.env("XDG_RUNTIME_DIR") ?? "/tmp") + "/end4-kde/bridge.sock"

    property bool online: false
    signal shortcutPressed(string name)
    signal windowActivated(string windowId)

    // Snapshot fields are applied individually so a focus-only or
    // active-desktop-only snapshot never replaces the unchanged collections.
    // `state` keeps the aggregate shape for existing consumers.
    property var windows: []
    property var desktops: []
    property var outputs: []
    property int activeDesktopIndex: 1
    property string activeWindowId: ""
    property string activeOutput: ""

    property var state: ({
        windows: [],
        desktops: [],
        outputs: [],
        activeDesktopIndex: 1,
        activeWindowId: "",
        activeOutput: ""
    })

    // `active` is deliberately absent: it is the focus flag, already carried
    // by activeWindowId, so a focus move must not rebuild the window list.
    readonly property var windowKeys: [
        "id", "title", "class", "appId", "desktopIndex", "output",
        "x", "y", "width", "height", "minimized", "fullscreen", "sticky",
        "keepAbove", "skipTaskbar", "stackOrder"
    ]
    readonly property var desktopKeys: ["id", "name", "index"]
    readonly property var outputKeys: [
        "name", "x", "y", "width", "height", "scale",
        "reservedLeft", "reservedTop", "reservedRight", "reservedBottom"
    ]

    function listMatches(previous, next, keys) {
        const before = previous ?? [];
        const after = next ?? [];
        if (before.length !== after.length)
            return false;
        for (let i = 0; i < after.length; i++) {
            const oldItem = before[i] ?? {};
            const newItem = after[i] ?? {};
            for (let k = 0; k < keys.length; k++) {
                if (oldItem[keys[k]] !== newItem[keys[k]])
                    return false;
            }
        }
        return true;
    }

    function applySnapshot(data) {
        const nextWindows = data.windows ?? [];
        const nextDesktops = data.desktops ?? [];
        const nextOutputs = data.outputs ?? [];
        const nextDesktopIndex = Number(data.activeDesktopIndex ?? 1);
        const nextWindowId = String(data.activeWindowId ?? "");
        const nextOutput = String(data.activeOutput ?? "");

        if (!listMatches(root.windows, nextWindows, root.windowKeys))
            root.windows = nextWindows;
        if (!listMatches(root.desktops, nextDesktops, root.desktopKeys))
            root.desktops = nextDesktops;
        if (!listMatches(root.outputs, nextOutputs, root.outputKeys))
            root.outputs = nextOutputs;
        if (root.activeDesktopIndex !== nextDesktopIndex)
            root.activeDesktopIndex = nextDesktopIndex;
        if (root.activeWindowId !== nextWindowId)
            root.activeWindowId = nextWindowId;
        if (root.activeOutput !== nextOutput)
            root.activeOutput = nextOutput;

        const current = root.state;
        if (current.windows !== root.windows
                || current.desktops !== root.desktops
                || current.outputs !== root.outputs
                || current.activeDesktopIndex !== root.activeDesktopIndex
                || current.activeWindowId !== root.activeWindowId
                || current.activeOutput !== root.activeOutput)
            root.state = {
                windows: root.windows,
                desktops: root.desktops,
                outputs: root.outputs,
                activeDesktopIndex: root.activeDesktopIndex,
                activeWindowId: root.activeWindowId,
                activeOutput: root.activeOutput
            };
    }

    function send(message) {
        if (!socket.connected)
            return false;
        socket.write(JSON.stringify(message) + "\n");
        socket.flush();
        return true;
    }

    function sendCommand(command, args) {
        return root.send(Object.assign({
            cmd: command
        }, args ?? {}));
    }

    Socket {
        id: socket
        path: root.socketPath
        connected: true

        parser: SplitParser {
            onRead: line => {
                if (!line || line.length === 0)
                    return;
                try {
                    const message = JSON.parse(line);
                    if (message.type === "state") {
                        root.applySnapshot(message.data ?? {});
                        root.online = true;
                    } else if (message.type === "shortcut") {
                        root.shortcutPressed(message.name);
                    } else if (message.type === "event" && message.name === "windowActivated") {
                        root.windowActivated(message.windowId ?? "");
                    } else if (message.type === "error") {
                        console.warn("[KWinBridge] command failed: " + message.error);
                    }
                } catch (error) {
                    console.warn("[KWinBridge] malformed message: " + line);
                }
            }
        }

        onConnectionStateChanged: {
            if (connected) {
                root.online = true;
            } else {
                root.online = false;
                retryTimer.restart();
            }
        }
    }

    Timer {
        id: retryTimer
        interval: 1000
        repeat: true
        running: !root.online
        onTriggered: socket.connected = true
    }
}
