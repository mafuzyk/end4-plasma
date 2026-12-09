import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common

/**
 * KWin window preview.
 *
 * ToplevelManager/ScreencopyView only work on wlroots compositors. On KWin we
 * ask org.kde.KWin.ScreenShot2 for one window frame, cache it as a PNG and
 * reload the Image with a cache-busting query. Captures stay on demand: nothing
 * runs unless `active` is true and a window id is set.
 */
Item {
    id: root

    property string windowId: ""
    property string cacheKey: "preview"
    property real windowWidth: 0
    property real windowHeight: 0
    property bool active: true
    property int maxWidth: 640
    property int maxHeight: 400
    property int captureScale: 2
    property int refreshInterval: 1000
    property bool live: true

    readonly property string captureBinary: Directories.home + "/.local/bin/end4-window-capture"

    readonly property string cachePath: "/tmp/quickshell/window-previews/"
        + cacheKey.replace(/[^A-Za-z0-9_.-]/g, "_") + "-"
        + windowId.replace(/[^A-Za-z0-9_.-]/g, "_") + ".png"
    property int revision: 0
    property bool failed: false
    property int activeSlot: 0
    property string pendingUrl: ""

    readonly property bool hasImage: revision > 0 && !failed
    readonly property real aspect: (windowWidth > 0 && windowHeight > 0)
        ? windowWidth / windowHeight
        : 16 / 9
    readonly property real fittedWidth: Math.min(maxWidth, maxHeight * aspect)
    readonly property real fittedHeight: fittedWidth / aspect

    implicitWidth: fittedWidth
    implicitHeight: fittedHeight

    // Double-buffered Image slots so reloading the live PNG never flashes
    // blank while the next frame decodes asynchronously.
    Image {
        id: slot0
        anchors.fill: parent
        asynchronous: true
        cache: false
        fillMode: Image.PreserveAspectFit
        z: root.activeSlot === 0 ? 1 : 0
        visible: root.hasImage && (root.activeSlot === 0 ? status === Image.Ready : slot1.status !== Image.Ready)
        onStatusChanged: {
            if (status === Image.Ready && source.toString() === root.pendingUrl && root.pendingUrl !== "")
                root.activeSlot = 0
        }
    }

    Image {
        id: slot1
        anchors.fill: parent
        asynchronous: true
        cache: false
        fillMode: Image.PreserveAspectFit
        z: root.activeSlot === 1 ? 1 : 0
        visible: root.hasImage && (root.activeSlot === 1 ? status === Image.Ready : slot0.status !== Image.Ready)
        onStatusChanged: {
            if (status === Image.Ready && source.toString() === root.pendingUrl && root.pendingUrl !== "")
                root.activeSlot = 1
        }
    }

    function loadNextFrame() {
        if (!root.hasImage) {
            root.pendingUrl = ""
            slot0.source = ""
            slot1.source = ""
            return
        }
        const url = "file://" + root.cachePath + "?t=" + root.revision
        root.pendingUrl = url
        if (root.activeSlot === 0)
            slot1.source = url
        else
            slot0.source = url
    }

    onRevisionChanged: loadNextFrame()
    onFailedChanged: if (failed) loadNextFrame()

    Process {
        id: captureProc
        command: [root.captureBinary, root.windowId, root.cachePath,
            String(root.maxWidth * root.captureScale),
            String(root.maxHeight * root.captureScale)]
        onExited: (code, status) => {
            if (code === 0) {
                root.failed = false
                root.revision++
            } else {
                root.failed = true
            }
        }
    }

    Timer {
        id: refreshTimer
        interval: root.refreshInterval
        repeat: root.live
        running: root.active && root.live && root.windowId !== ""
        onTriggered: root.capture()
    }

    onActiveChanged: {
        if (active) {
            failed = false
            capture()
        } else {
            refreshTimer.stop()
        }
    }

    onWindowIdChanged: {
        revision = 0
        failed = false
        if (active && windowId !== "") capture()
    }

    function capture() {
        if (!root.active || root.windowId === "" || captureProc.running)
            return
        captureProc.running = true
    }
}
