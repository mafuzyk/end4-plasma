pragma Singleton
pragma ComponentBehavior: Bound

import qs
import qs.modules.common
import qs.modules.common.functions
import qs.services
import QtQuick
import Quickshell
import Quickshell.Io
import "greeter_snapshot.js" as SnapshotBuilder

/**
 * Writes ~/.local/share/end4-pC/greeter/snapshot.json so the KDE greeter
 * lock theme (and, indirectly, preset-following themes) can follow the
 * current preset: palette, wallpaper, weather, resources and timer.
 *
 * Contract: docs/greeter-snapshot.md (LOCKSCREEN-GREETER-DESIGN.md §2.2).
 * No window titles, notifications, media data or secrets ever enter the
 * file; the payload is built from an allowlist (greeter_snapshot.js) and
 * re-validated by scripts/greeter/write_snapshot.py before an atomic
 * temp-file + rename write.
 *
 * Triggers: palette change (preset/material), wallpaper change (config;
 * also kicks off pre-blur generation), weather refresh, timer
 * start/stop, resource polls (gated to one write per 10 s), screen lock
 * (forced flush), and a 30 s heartbeat so generatedAtEpochSec stays
 * fresh while locked. All writes are throttled/coalesced to at most one
 * per second, except writeNow().
 */
Singleton {
    id: root

    readonly property string snapshotPath: Directories.greeterSnapshotPath
    property string blurredPath: ""
    property real blurRevision: 0
    property string blurSourceFor: ""
    property real lastWriteAtSec: -1000
    property real lastResourceTriggerAtSec: -1000
    property real weatherUpdatedAtSec: 0
    property bool writePending: false
    property bool forcePending: false

    readonly property var primaryScreen: (Quickshell.screens && Quickshell.screens.length > 0) ? Quickshell.screens[0] : null

    // Recomputed whenever any palette role (or darkmode) changes; the
    // onPaletteKeyChanged handler below is the palette/preset trigger.
    readonly property string paletteKey: [
        Appearance.m3colors.m3primary, Appearance.m3colors.m3onPrimary,
        Appearance.m3colors.m3surface, Appearance.m3colors.m3onSurface,
        Appearance.m3colors.m3surfaceContainer, Appearance.m3colors.m3onSurfaceVariant,
        Appearance.m3colors.m3error, Appearance.m3colors.m3onError,
        Appearance.m3colors.m3errorContainer, Appearance.m3colors.m3onErrorContainer,
        Appearance.m3colors.m3scrim, Appearance.m3colors.m3outline,
        Appearance.m3colors.darkmode
    ].join("|")

    readonly property string wallpaperSharpPath: FileUtils.trimFileProtocol(Config.options.background.wallpaperPath ?? "")

    onPaletteKeyChanged: root.requestWrite()

    onWallpaperSharpPathChanged: {
        // The pre-blurred derivative belongs to the previous wallpaper.
        root.blurredPath = "";
        blurDebounce.restart();
        root.publishSddmSelection();
        root.requestWrite();
    }

    Component.onCompleted: {
        ResourceUsage.consumers++;
        Qt.callLater(() => {
            root.requestWrite();
            root.publishSddmSelection();
        });
        if (root.wallpaperSharpPath)
            blurDebounce.restart();
    }
    Component.onDestruction: {
        ResourceUsage.consumers--;
    }

    function paletteInput() {
        const m = Appearance.m3colors;
        return {
            primary: "" + m.m3primary,
            onPrimary: "" + m.m3onPrimary,
            surface: "" + m.m3surface,
            onSurface: "" + m.m3onSurface,
            surfaceContainer: "" + m.m3surfaceContainer,
            onSurfaceVariant: "" + m.m3onSurfaceVariant,
            error: "" + m.m3error,
            onError: "" + m.m3onError,
            errorContainer: "" + m.m3errorContainer,
            onErrorContainer: "" + m.m3onErrorContainer,
            scrim: "" + m.m3scrim,
            outline: "" + m.m3outline
        };
    }

    function weatherInput() {
        const raw = parseFloat(Weather.data?.temp ?? "");
        if (isNaN(raw))
            return null;
        const now = Date.now() / 1000;
        if (root.weatherUpdatedAtSec <= 0)
            root.weatherUpdatedAtSec = now;
        // Same 120 s freshness window as snapshot staleAfterSec: weather
        // fetched long ago is dropped instead of being re-stamped fresh
        // by the heartbeat.
        if (now - root.weatherUpdatedAtSec > SnapshotBuilder.STALE_AFTER_SEC)
            return null;
        const tempC = Weather.useUSCS ? (raw - 32) * 5 / 9 : raw;
        const d = Weather.data;
        return { tempC: tempC, condition: d?.description ?? "", wCode: d?.wCode ?? 0 };
    }

    function resourcesInput() {
        return {
            cpuPct: ResourceUsage.cpuUsage * 100,
            memPct: ResourceUsage.memoryUsedPercentage * 100,
            batteryPct: Battery.available ? Battery.percentage * 100 : null,
            diskPct: ResourceUsage.diskUsedPercentage * 100
        };
    }

    function timerInput() {
        if (TimerService.countdownRunning) {
            return {
                endsAtEpochSec: TimerService.countdownStart + TimerService.countdownDuration,
                label: "Countdown"
            };
        }
        if (TimerService.pomodoroRunning) {
            return {
                endsAtEpochSec: Math.floor(Date.now() / 1000) + Math.max(0, TimerService.pomodoroSecondsLeft),
                label: TimerService.pomodoroBreak ? "Break" : "Focus"
            };
        }
        return null;
    }

    function snapshotInput() {
        const s = root.primaryScreen;
        return {
            palette: root.paletteInput(),
            darkmode: Appearance.m3colors.darkmode,
            wallpaperSharp: root.wallpaperSharpPath,
            wallpaperBlurred: root.blurredPath,
            wallpaperBlurRevision: root.blurRevision,
            primaryScreen: s ? { name: s.name, width: s.width, height: s.height } : null,
            weather: root.weatherInput(),
            resources: root.resourcesInput(),
            timer: root.timerInput()
        };
    }

    // --- Write path: throttle >= 1 s, coalesce bursts, atomic rename ---

    function requestWrite() {
        if (writerProc.running) {
            root.writePending = true;
            return;
        }
        const now = Date.now() / 1000;
        if (now - root.lastWriteAtSec < 1) {
            root.writePending = true;
            throttleTimer.restart();
            return;
        }
        root.doWrite();
    }

    // Immediate flush bypassing the throttle. Used when the lock starts
    // and by the IPC test hook so a snapshot can be produced without
    // locking the live session.
    function writeNow() {
        if (writerProc.running) {
            root.writePending = true;
            root.forcePending = true;
            return;
        }
        root.doWrite();
    }

    function doWrite() {
        root.writePending = false;
        root.forcePending = false;
        root.lastWriteAtSec = Date.now() / 1000;
        const snapshot = SnapshotBuilder.buildSnapshot(root.snapshotInput(), Math.floor(Date.now() / 1000));
        writerProc.command = ["python3", Directories.greeterWriteScriptPath, root.snapshotPath, JSON.stringify(snapshot)];
        writerProc.running = true;
    }

    Process {
        id: writerProc
        onExited: (code, status) => {
            if (code !== 0)
                console.warn("[GreeterSnapshot] write_snapshot.py exited", code, status);
            if (root.writePending) {
                if (root.forcePending)
                    root.doWrite();
                else
                    root.requestWrite();
            }
        }
    }

    Timer {
        id: throttleTimer
        interval: 1000
        repeat: false
        onTriggered: {
            if (root.writePending)
                root.doWrite();
        }
    }

    // Heartbeat: keeps generatedAtEpochSec fresh (30 s, inside the 120 s
    // stale window) while locked and bounds staleness of every field.
    Timer {
        interval: 30000
        running: true
        repeat: true
        onTriggered: root.requestWrite()
    }

    property string sddmSelectionSource: ""
    function publishSddmSelection() {
        if (WM.compositor !== "kwin" || sddmSelectionProc.running)
            return;
        sddmSelectionSource = wallpaperSharpPath;
        sddmSelectionProc.command = ["python3", Directories.greeterSddmScriptPath, sddmSelectionSource];
        sddmSelectionProc.running = true;
    }

    Process {
        id: sddmSelectionProc
        onExited: {
            if (root.sddmSelectionSource !== root.wallpaperSharpPath)
                root.publishSddmSelection();
        }
    }

    // --- Pre-blurred wallpaper derivative (greeter has no live blur) ---

    Timer {
        id: blurDebounce
        interval: 1500
        repeat: false
        onTriggered: root.generateBlur()
    }

    function generateBlur() {
        const src = root.wallpaperSharpPath;
        if (!src || !/\.(jpe?g|png|webp|avif|bmp)$/i.test(src))
            return;
        if (blurProc.running)
            return;
        const out = Directories.greeterBlurredWallpaperPath;
        root.blurSourceFor = src;
        blurProc.command = ["python3", Directories.greeterBlurScriptPath, src, out];
        blurProc.running = true;
    }

    Process {
        id: blurProc
        onExited: (code, status) => {
            if (root.blurSourceFor !== root.wallpaperSharpPath) {
                blurDebounce.restart();
                return;
            }
            if (code !== 0) {
                console.warn("[GreeterSnapshot] wallpaper pre-blur failed; sharp only", code, status);
                return;
            }
            // A newer wallpaper may have been selected while blurring;
            // only publish the derivative if it still matches.
            if (root.blurSourceFor === root.wallpaperSharpPath) {
                root.blurRevision = Date.now();
                root.blurredPath = Directories.greeterBlurredWallpaperPath;
                root.requestWrite();
            }
        }
    }

    // --- Change triggers ---

    Connections {
        target: GlobalStates
        function onScreenLockedChanged() {
            if (GlobalStates.screenLocked)
                root.writeNow();
        }
    }

    Connections {
        target: Weather
        function onDataChanged() {
            root.weatherUpdatedAtSec = Date.now() / 1000;
            root.requestWrite();
        }
    }

    Connections {
        target: TimerService
        function onCountdownRunningChanged() { root.requestWrite(); }
        function onPomodoroRunningChanged() { root.requestWrite(); }
    }

    Connections {
        target: ResourceUsage
        function onCpuUsageChanged() {
            const now = Date.now() / 1000;
            if (now - root.lastResourceTriggerAtSec >= 10) {
                root.lastResourceTriggerAtSec = now;
                root.requestWrite();
            }
        }
    }

    // Test/debug hook: trigger a snapshot write without locking.
    //   qs ipc call greeterSnapshot writeNow
    // `write` is the throttled variant; `writeNow` forces an immediate
    // flush (and is what the lock-start path uses internally).
    IpcHandler {
        target: "greeterSnapshot"

        function write(): void {
            root.requestWrite();
        }

        function writeNow(): void {
            root.writeNow();
        }
    }
}
