pragma Singleton
pragma ComponentBehavior: Bound

// From https://github.com/caelestia-dots/shell with modifications.
// License: GPLv3

import qs.modules.common
import qs.modules.common.functions
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import QtQuick

/**
 * For managing brightness of monitors. Supports both brightnessctl and ddcutil.
 */
Singleton {
    id: root
    signal brightnessChanged()

    property var ddcMonitors: []
    readonly property list<BrightnessMonitor> monitors: Quickshell.screens.map(screen => monitorComp.createObject(root, {
        screen
    }))

    function getMonitorForScreen(screen: ShellScreen): var {
        return monitors.find(m => m.screen === screen);
    }

    // Hyprsunset gamma and Hyprland focus events only exist on Hyprland. On KWin
    // both must stay untouched, otherwise the fallback would try to talk to a
    // compositor that is not running.
    function focusedOutputName(): string {
        return WM.compositor === "kwin"
            ? (WM.focusedMonitorName || monitors[0]?.screen?.name || "")
            : (Hyprland.focusedMonitor?.name ?? "");
    }

    function increaseBrightness(): void {
        ensureDdcInitialized();
        // if gamma is not yet 100, first increase gamma
        if (WM.compositor !== "kwin" && Hyprsunset.gamma !== 100) {
            Hyprsunset.setGamma(Hyprsunset.gamma + 5);
            return;
        }

        const focusedName = focusedOutputName();
        const monitor = monitors.find(m => focusedName === m.screen.name);
        if (monitor)
            monitor.setBrightness(monitor.brightness + 0.05);
    }

    function decreaseBrightness(): void {
        ensureDdcInitialized();
        const focusedName = focusedOutputName();
        const monitor = monitors.find(m => focusedName === m.screen.name);
        if (monitor && monitor.brightness > 0)
            monitor.setBrightness(monitor.brightness - 0.05);
        // if brightness is 0, then decrease gamma
        else if (WM.compositor !== "kwin") {
            Hyprsunset.setGamma(Hyprsunset.gamma - 5);
        }
    }

    reloadableId: "brightness"

    property bool ddcDetectTriggered: false
    // KWin: read brightness from kscreen-doctor instead of DDC/CI. Probing
    // /dev/i2c-* while KWin or PowerDevil owns the bus produces -EIO spam.
    property var kscreenBrightness: ({})
    property bool kscreenDetectTriggered: false

    Timer {
        id: ddcInitTimer
        interval: 1200
        repeat: false
        onTriggered: {
            if (WM.compositor === "kwin") {
                if (!kscreenProc.running && !root.kscreenDetectTriggered)
                    kscreenProc.running = true;
                return;
            }
            if (root.ddcDetectTriggered || ddcProc.running)
                return;
            root.ddcMonitors = [];
            root.ddcDetectTriggered = true;
            ddcProc.running = true;
        }
    }

    function ensureDdcInitialized(): void {
        if (WM.compositor === "kwin") {
            if (kscreenProc.running || root.kscreenDetectTriggered)
                return;
            root.kscreenDetectTriggered = true;
            kscreenProc.running = true;
            return;
        }
        if (ddcDetectTriggered || ddcProc.running)
            return;
        ddcInitTimer.stop();
        ddcMonitors = [];
        ddcDetectTriggered = true;
        ddcProc.running = true;
    }

    onMonitorsChanged: {
        ddcMonitors = [];
        ddcDetectTriggered = false;
        kscreenBrightness = ({});
        kscreenDetectTriggered = false;
        ddcInitTimer.restart();
    }

    function initializeMonitor(i: int): void {
        if (i >= monitors.length)
            return;
        monitors[i].initialize();
    }

    function ddcDetectFinished(): void {
        initializeMonitor(0);
    }

    Process {
        id: kscreenProc

        property bool completed: false
        command: ["kscreen-doctor", "-j"]
        onRunningChanged: {
            if (running) {
                completed = false;
            } else if (!completed) {
                completed = true;
                root.kscreenBrightness = ({});
                root.ddcDetectFinished();
            }
        }
        stdout: StdioCollector {
            onStreamFinished: {
                const map = {};
                try {
                    const data = JSON.parse(text);
                    for (const output of (data.outputs ?? [])) {
                        if (output?.connected === false)
                            continue;
                        const value = Number(output?.brightness);
                        const rawId = Number(output?.id);
                        if (output?.name && isFinite(value) && Number.isInteger(rawId) && rawId > 0) {
                            map[String(output.name)] = {
                                id: rawId,
                                brightness: Math.max(0, Math.min(1, value))
                            };
                        }
                    }
                } catch (e) {
                    // Resume with an empty map so every output falls back to
                    // brightnessctl instead of retrying forever.
                }
                root.kscreenBrightness = map;
            }
        }
        onExited: {
            if (!completed) {
                completed = true;
                root.ddcDetectFinished();
            }
        }
    }

    property var kscreenWriteQueue: ({})
    function queueKscreenBrightness(outputId: int, percent: int): void {
        const next = Object.assign({}, root.kscreenWriteQueue);
        next[String(outputId)] = percent;
        root.kscreenWriteQueue = next;
        root.drainKscreenWriteQueue();
    }
    function drainKscreenWriteQueue(): void {
        if (kscreenSetProc.running)
            return;
        const keys = Object.keys(root.kscreenWriteQueue);
        if (keys.length === 0)
            return;
        const id = keys[0];
        const percent = root.kscreenWriteQueue[id];
        const next = Object.assign({}, root.kscreenWriteQueue);
        delete next[id];
        root.kscreenWriteQueue = next;
        kscreenSetProc.command = ["kscreen-doctor", `output.${id}.brightness.${percent}`];
        kscreenSetProc.running = true;
    }
    Process {
        id: kscreenSetProc
        onExited: root.drainKscreenWriteQueue()
        onRunningChanged: {
            if (!running)
                Qt.callLater(() => root.drainKscreenWriteQueue());
        }
    }

    Process {
        id: ddcProc

        command: ["ddcutil", "detect", "--brief"]
        stdout: SplitParser {
            splitMarker: "\n\n"
            onRead: data => {
                if (data.startsWith("Display ")) {
                    const lines = data.split("\n").map(l => l.trim());
                    root.ddcMonitors.push({
                        name: lines.find(l => l.startsWith("DRM connector:")).split("-").slice(1).join('-'),
                        busNum: lines.find(l => l.startsWith("I2C bus:")).split("/dev/i2c-")[1]
                    });
                }
            }
        }
        onExited: root.ddcDetectFinished()
    }

    Process {
        id: setProc
    }

    component BrightnessMonitor: QtObject {
        id: monitor

        required property ShellScreen screen
        property bool isDdc
        // KWin only: kscreen-doctor reported this output, so brightness is
        // managed through KScreen instead of brightnessctl.
        property bool useKscreen
        property int kscreenId: 0
        property string busNum
        property int rawMaxBrightness: 100
        property real brightness
        property real brightnessMultiplier: 1.0
        property real multipliedBrightness: Math.max(0, Math.min(1, brightness * (Config.options.light.antiFlashbang.enable ? brightnessMultiplier : 1)))
        property bool ready: false
        // KWin applies brightness itself, so animating here would queue one
        // kscreen-doctor call per animation frame.
        property bool animateChanges: WM.compositor !== "kwin" && !monitor.isDdc

        onBrightnessChanged: {
            if (!monitor.ready) return;
            root.brightnessChanged();
        }

        Behavior on multipliedBrightness {
            enabled: monitor.animateChanges
            NumberAnimation {
                duration: 200
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Appearance.animationCurves.expressiveEffects
            }
        }
        onMultipliedBrightnessChanged: {
            if (!monitor.ready) return;
            if (monitor.animationEnabled) syncBrightness();
            else setTimer.restart();
        }

        function initialize() {
            monitor.ready = false;
            if (WM.compositor === "kwin") {
                const reported = root.kscreenBrightness[screen.name];
                monitor.isDdc = false;
                monitor.busNum = "";
                monitor.useKscreen = reported !== undefined;
                monitor.kscreenId = reported?.id ?? 0;
                if (monitor.useKscreen) {
                    monitor.rawMaxBrightness = 100;
                    monitor.brightness = Math.max(0, Math.min(1, Number(reported.brightness)));
                    monitor.ready = true;
                    // Nothing to probe asynchronously, continue with the next output.
                    root.initializeMonitor(root.monitors.indexOf(monitor) + 1);
                    return;
                }
                // kscreen-doctor did not report brightness for this output
                // (e.g. a virtual output), so brightnessctl remains the fallback.
            }
            const match = root.ddcMonitors.find(m => m.name === screen.name && !root.monitors.slice(0, root.monitors.indexOf(this)).some(mon => mon.busNum === m.busNum));
            isDdc = !!match;
            busNum = match?.busNum ?? "";
            initProc.command = isDdc ? ["ddcutil", "-b", busNum, "getvcp", "10", "--brief"] : ["sh", "-c", `echo "a b c $(brightnessctl g) $(brightnessctl m)"`];
            initProc.running = true;
        }

        readonly property Process initProc: Process {
            stdout: SplitParser {
                onRead: data => {
                    const [, , , current, max] = data.split(" ");
                    const parsedCurrent = parseInt(current);
                    const parsedMax = parseInt(max);
                    if (!isFinite(parsedCurrent) || !isFinite(parsedMax) || parsedMax <= 0)
                        return;
                    monitor.rawMaxBrightness = parsedMax;
                    monitor.brightness = parsedCurrent / monitor.rawMaxBrightness;
                    monitor.ready = true;
                }
            }
            onExited: (exitCode, exitStatus) => {
                initializeMonitor(root.monitors.indexOf(monitor) + 1);
            }
        }

        // We need a delay for DDC monitors because they can be quite slow and might act weird with rapid changes
        property var setTimer: Timer {
            id: setTimer
            interval: monitor.isDdc ? 300 : 0
            onTriggered: {
                syncBrightness();
            }
        }

        function syncBrightness() {
            if (!monitor.ready || !isFinite(monitor.multipliedBrightness))
                return;
            const brightnessValue = Math.max(monitor.multipliedBrightness, 0);
            if (monitor.useKscreen) {
                if (monitor.kscreenId <= 0)
                    return;
                const percent = Math.max(1, Math.min(100, Math.round(brightnessValue * 100)));
                root.queueKscreenBrightness(monitor.kscreenId, percent);
            } else if (isDdc) {
                const rawValueRounded = Math.max(Math.floor(brightnessValue * monitor.rawMaxBrightness), 1);
                setProc.exec(["ddcutil", "-b", busNum, "setvcp", "10", rawValueRounded]);
            } else {
                const valuePercentNumber = Math.floor(brightnessValue * 100);
                let valuePercent = `${valuePercentNumber}%`;
                if (valuePercentNumber == 0) valuePercent = "1"; // Prevent fully black
                setProc.exec(["brightnessctl", "--class", "backlight", "s", valuePercent, "--quiet"])
            }
        }

        function setBrightness(value: real): void {
            value = Math.max(0, Math.min(1, value));
            monitor.brightness = value;
        }

        function setBrightnessMultiplier(value: real): void {
            monitor.brightnessMultiplier = value;
        }
    }

    Component {
        id: monitorComp

        BrightnessMonitor {}
    }

    // Anti-flashbang
    property int workspaceAnimationDelay: 500
    property int contentSwitchDelay: 30
    property string screenshotDir: "/tmp/quickshell/brightness/antiflashbang"
    function brightnessMultiplierForLightness(x: real): real {
        // I hand picked some values and fitted an exponential curve for this
        // 6.600135 + 216.360356 * e^(-0.0811129189x)
        // Division by 100 is to normalize to [0, 1]
        return (6.600135 + 216.360356 * Math.pow(Math.E, -0.0811129189 * x)) / 100.0;
    }
    Variants {
        model: Quickshell.screens
        Scope {
            id: screenScope
            required property var modelData
            property string screenName: modelData.name
            property string screenshotPath: `${root.screenshotDir}/screenshot-${screenName}.png`
            Connections {
                enabled: WM.compositor !== "kwin" && Config.options.light.antiFlashbang.enable && Appearance.m3colors.darkmode
                target: Hyprland
                function onRawEvent(event) {
                    if (["activewindowv2", "windowtitlev2"].includes(event.name)) {
                        screenshotTimer.interval = root.contentSwitchDelay;
                        screenshotTimer.restart();
                    } else if (["workspacev2"].includes(event.name)) {
                        screenshotTimer.interval = root.workspaceAnimationDelay;
                        screenshotTimer.restart();
                    }
                }
            }

            Timer {
                id: screenshotTimer
                interval: 700 // This is what I have for a Hyprland ws anim
                onTriggered: {
                    screenshotProc.running = false;
                    screenshotProc.running = true;
                }
            }

            Process {
                id: screenshotProc
                command: ["bash", "-c",
                    `mkdir -p '${StringUtils.shellSingleQuoteEscape(root.screenshotDir)}'`
                    + ` && grim -o '${StringUtils.shellSingleQuoteEscape(screenScope.screenName)}' -`
                    + ` | magick png:- -colorspace Gray -format "%[fx:mean*100]" info:`
                ]
                stdout: StdioCollector {
                    id: lightnessCollector
                    onStreamFinished: {
                        Quickshell.execDetached(["rm", screenScope.screenshotPath]); // Cleanup
                        const lightness = lightnessCollector.text
                        const newMultiplier = root.brightnessMultiplierForLightness(parseFloat(lightness))
                        Brightness.getMonitorForScreen(screenScope.modelData).setBrightnessMultiplier(newMultiplier)
                    }
                }
            }
        }
    }

    // External trigger points

    IpcHandler {
        target: "brightness"

        function increment() {
            onPressed: root.increaseBrightness()
        }

        function decrement() {
            onPressed: root.decreaseBrightness()
        }
    }

    CompositorGlobalShortcut {
        name: "brightnessIncrease"
        description: "Increase brightness"
        onPressed: root.increaseBrightness()
    }

    CompositorGlobalShortcut {
        name: "brightnessDecrease"
        description: "Decrease brightness"
        onPressed: root.decreaseBrightness()
    }
}
