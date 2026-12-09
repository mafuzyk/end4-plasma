// end4-pC KWin bridge
//
// Serializes the KWin window/desktop/output state that end4-pC expects from
// Hyprland and pushes it to the Python bridge daemon over D-Bus. The daemon
// relays it to the Quickshell shell through a unix socket.
//
// Loaded as a normal KWin script (see metadata.json).

const SERVICE = "org.end4.KWinBridge";
const OBJECT = "/State";
const IFACE = "org.end4.KWinBridge";
const IGNORED_CLASSES = ["plasmashell", "kwin_wayland", "kwin_wayland_wrapper", "ksmserver", "kdesktop"];

var lastState = "";
var watchedScreens = [];

function safe(fn, fallback) {
    try {
        return fn();
    } catch (e) {
        return fallback;
    }
}

function desktopIndex(desktop) {
    if (!desktop) return -1;
    const n = safe(function () { return desktop.x11DesktopNumber; }, undefined);
    if (n !== undefined && n !== null) return n;
    return -1;
}

function desktops() {
    let list = safe(function () { return workspace.desktops; }, null);
    if (!list || list.length === 0) {
        const count = safe(function () { return workspace.numDesktops; }, 1) || 1;
        const current = safe(function () { return workspace.currentDesktop; }, null);
        const currentIndex = desktopIndex(current);
        list = [];
        for (let i = 1; i <= count; i++) {
            list.push({ id: "desktop-" + i, name: "Desktop " + i, index: i, _synthetic: true });
        }
        return {
            desktops: list,
            activeIndex: currentIndex > 0 ? currentIndex : 1
        };
    }
    const out = [];
    for (let i = 0; i < list.length; i++) {
        const d = list[i];
        let index = desktopIndex(d);
        if (index < 0) index = i + 1;
        out.push({
            id: safe(function () { return String(d.id); }, "desktop-" + index),
            name: safe(function () { return String(d.name); }, "Desktop " + index),
            index: index
        });
    }
    const current = safe(function () { return workspace.currentDesktop; }, null);
    let activeIndex = desktopIndex(current);
    if (activeIndex < 0) {
        const currentId = safe(function () { return String(workspace.currentDesktop.id); }, "");
        const match = out.find(function (d) { return d.id === currentId; });
        activeIndex = match ? match.index : 1;
    }
    return { desktops: out, activeIndex: activeIndex };
}

// KWin 6 exposes outputs on `workspace.screens`; `workspace.outputs` is the
// legacy fallback for older builds.
function screenList() {
    const screens = safe(function () { return workspace.screens; }, null);
    if (screens && screens.length > 0) return screens;
    return safe(function () { return workspace.outputs; }, []) || [];
}

// KWin's clientAreaOption order: PlacementArea=0, MovementArea=1, MaximizeArea=2
// (see /usr/include/kwin/effect/globals.h). Prefer the named enum when the
// script engine exposes it.
function maximizeAreaOption() {
    const option = safe(function () { return KWin.MaximizeArea; }, null);
    return typeof option === "number" ? option : 2;
}

function outputs() {
    const list = screenList();
    const currentDesktop = safe(function () { return workspace.currentDesktop; }, null);
    const areaOption = maximizeAreaOption();
    const out = [];
    for (let i = 0; i < list.length; i++) {
        const o = list[i];
        const g = safe(function () { return o.geometry; }, null);
        const area = (g && currentDesktop) ? safe(function () {
            return workspace.clientArea(areaOption, o, currentDesktop);
        }, null) : null;
        const rLeft = (g && area) ? Math.max(0, Math.round(area.x - g.x)) : 0;
        const rTop = (g && area) ? Math.max(0, Math.round(area.y - g.y)) : 0;
        const rRight = (g && area) ? Math.max(0, Math.round((g.x + g.width) - (area.x + area.width))) : 0;
        const rBottom = (g && area) ? Math.max(0, Math.round((g.y + g.height) - (area.y + area.height))) : 0;
        out.push({
            name: safe(function () { return String(o.name); }, "output-" + i),
            x: g ? g.x : 0,
            y: g ? g.y : 0,
            width: g ? g.width : 0,
            height: g ? g.height : 0,
            // LogicalOutput.devicePixelRatio is the exact fractional scale;
            // Qt's QScreen::devicePixelRatio rounds 1.25 up to 2.
            scale: safe(function () { return o.devicePixelRatio; }, 1),
            reservedLeft: rLeft,
            reservedTop: rTop,
            reservedRight: rRight,
            reservedBottom: rBottom
        });
    }
    return out;
}

function windows(activeIndex) {
    const list = safe(function () { return workspace.windowList(); }, []) || [];
    // KWin 6 exposes `workspace.stackingOrder` (bottom to top). windowList()
    // order is not the Z-order, so use it only as a fallback.
    const stacking = safe(function () { return workspace.stackingOrder; }, null);
    const stackList = stacking && stacking.length ? stacking : list;
    const stackIndex = {};
    for (let s = 0; s < stackList.length; s++) {
        const sw = stackList[s];
        if (!sw) continue;
        const sid = safe(function () { return String(sw.internalId); }, "");
        if (sid) stackIndex[sid] = s;
    }
    const active = safe(function () { return workspace.activeWindow; }, null);
    const activeId = active ? safe(function () { return String(active.internalId); }, "") : "";
    const out = [];
    for (let i = 0; i < list.length; i++) {
        const w = list[i];
        if (!w) continue;
        if (safe(function () { return w.deleted; }, false)) continue;
        if (safe(function () { return Boolean(w.skipTaskbar); }, false)) continue;
        const wmClass = safe(function () { return String(w.resourceClass); }, "");
        if (IGNORED_CLASSES.indexOf(wmClass) !== -1) continue;

        let wsIndex = -1;
        const winsDesktops = safe(function () { return w.desktops; }, null);
        if (winsDesktops && winsDesktops.length > 0) {
            wsIndex = desktopIndex(winsDesktops[0]);
        } else {
            wsIndex = desktopIndex(safe(function () { return w.desktop; }, null));
        }
        if (wsIndex < 0) wsIndex = activeIndex;

        const g = safe(function () { return w.frameGeometry; }, null);
        const output = safe(function () { return w.output; }, null);
        const id = safe(function () { return String(w.internalId); }, "window-" + i);

        out.push({
            id: id,
            title: safe(function () { return String(w.caption); }, ""),
            class: safe(function () { return String(w.resourceClass); }, ""),
            appId: safe(function () { return String(w.resourceClass); }, ""),
            desktopIndex: wsIndex,
            output: output ? safe(function () { return String(output.name); }, "") : "",
            x: g ? g.x : 0,
            y: g ? g.y : 0,
            width: g ? g.width : 0,
            height: g ? g.height : 0,
            minimized: safe(function () { return Boolean(w.minimized); }, false),
            fullscreen: safe(function () { return Boolean(w.fullScreen); }, false),
            sticky: safe(function () { return Boolean(w.onAllDesktops); }, false),
            keepAbove: safe(function () { return Boolean(w.keepAbove); }, false),
            skipTaskbar: safe(function () { return Boolean(w.skipTaskbar); }, false),
            stackOrder: stackIndex[id] !== undefined ? stackIndex[id] : i,
            active: safe(function () { return String(w.internalId); }, "") === activeId
        });
    }
    return out;
}

function snapshot() {
    const desk = desktops();
    const winList = windows(desk.activeIndex);
    const activeWin = winList.find(function (w) { return w.active; }) || null;
    return JSON.stringify({
        windows: winList,
        desktops: desk.desktops,
        activeDesktopIndex: desk.activeIndex,
        outputs: outputs(),
        activeOutput: activeWin ? activeWin.output : "",
        activeWindowId: activeWin ? activeWin.id : "",
        activity: safe(function () { return String(workspace.currentActivity); }, ""),
        timestamp: Date.now()
    });
}

function push() {
    try {
        const state = snapshot();
        if (state === lastState) return;
        lastState = state;
        callDBus(SERVICE, OBJECT, IFACE, "PushState", state);
    } catch (e) {
        console.warn("[end4-pC bridge] push failed: " + e);
    }
}

function watchWindow(w) {
    if (!w) return;
    const signals = [
        "captionChanged",
        "frameGeometryChanged",
        "minimizedChanged",
        "fullScreenChanged",
        "skipTaskbarChanged",
        "keepAboveChanged",
        "desktopsChanged",
        "outputChanged"
    ];
    for (let i = 0; i < signals.length; i++) {
        try {
            const signal = w[signals[i]];
            if (signal && signal.connect) signal.connect(push);
        } catch (e) {
            // Signal not available in this KWin version.
        }
    }
}

function watchScreen(o) {
    if (!o || watchedScreens.indexOf(o) !== -1) return;
    watchedScreens.push(o);
    const signal = safe(function () { return o.geometryChanged; }, null);
    if (signal && signal.connect) signal.connect(push);
}

function watchScreens() {
    const list = screenList();
    for (let i = 0; i < list.length; i++) watchScreen(list[i]);
}

function watchWorkspace() {
    const signals = [
        "windowActivated",
        "windowAdded",
        "windowRemoved",
        "stackingOrderChanged",
        "currentDesktopChanged",
        "currentActivityChanged",
        "numberScreensChanged",
        "screensChanged",
        "screenOrderChanged",
        "outputsChanged",
        "outputOrderChanged",
        "geometryChanged",
        "desktopCreated",
        "desktopRemoved",
        "desktopNameChanged",
        "outputAdded",
        "outputRemoved"
    ];
    for (let i = 0; i < signals.length; i++) {
        try {
            const signal = workspace[signals[i]];
            if (signal && signal.connect) {
                if (signals[i] === "windowAdded") {
                    signal.connect(function (w) {
                        watchWindow(w);
                        push();
                    });
                } else if (signals[i] === "screensChanged" || signals[i] === "outputsChanged") {
                    signal.connect(function () {
                        watchScreens();
                        push();
                    });
                } else {
                    signal.connect(push);
                }
            }
        } catch (e) {
            // Signal not available in this KWin version.
        }
    }
}

watchWorkspace();
watchScreens();
const initial = safe(function () { return workspace.windowList(); }, []) || [];
for (let i = 0; i < initial.length; i++) watchWindow(initial[i]);

// Outside-click dismissal: report activations of real application windows so
// the shell can close launcher/sidebars. Layer-shell panels are ignored.
workspace.windowActivated.connect(function (w) {
    if (!w) return;
    if (safe(function () { return Boolean(w.skipTaskbar); }, false)) return;
    const wmClass = safe(function () { return String(w.resourceClass); }, "");
    if (!wmClass) return;
    callDBus(SERVICE, OBJECT, IFACE, "WindowActivated", String(w.internalId));
});

function resolveDesktop(index) {
    const num = Math.floor(Number(index));
    if (!isFinite(num) || num < 1) return null;
    const list = safe(function () { return workspace.desktops; }, null);
    if (!list || list.length === 0) return null;
    for (let i = 0; i < list.length; i++) {
        if (desktopIndex(list[i]) === num) return list[i];
    }
    if (num <= list.length) return list[num - 1];
    return null;
}

function moveWindowToDesktop(w, index) {
    if (!w) return false;
    const num = Math.floor(Number(index));
    if (!isFinite(num) || num < 1) return false;
    if (safe(function () { return Boolean(w.deleted || w.skipTaskbar || w.dock || w.desktopWindow); }, false)) return false;
    const wmClass = safe(function () { return String(w.resourceClass); }, "").toLowerCase();
    if (IGNORED_CLASSES.indexOf(wmClass) !== -1 || wmClass === "quickshell" || wmClass === "org.quickshell") return false;

    const list = safe(function () { return workspace.desktops; }, null);
    if (list && list.length > 0) {
        const target = resolveDesktop(num);
        if (!target) return false;
        if (typeof w.desktops !== "undefined") {
            w.desktops = [target];
        } else {
            w.desktop = num;
        }
        push();
        return true;
    }

    const count = safe(function () { return workspace.numDesktops; }, 0);
    if (count > 0 && num > count) return false;
    w.desktop = num;
    push();
    return true;
}

function moveActiveWindowToDesktop(index) {
    const w = safe(function () { return workspace.activeWindow; }, null);
    return moveWindowToDesktop(w, index);
}

// Global shortcuts. Registered with KWin so they show up in System Settings and
// can be rebound there.
function sendShortcut(name) {
    callDBus(SERVICE, OBJECT, IFACE, "ShortcutPressed", name);
}

const shortcuts = [
    ["end4-overview", "end4-pC: Toggle overview", "Meta+Tab", "overview"],
    ["end4-sidebar-left", "end4-pC: Left sidebar", "Meta+A", "sidebar-left"],
    ["end4-sidebar-right", "end4-pC: Right sidebar", "Meta+Shift+A", "sidebar-right"],
    ["end4-settings", "end4-pC: Settings", "Meta+,", "settings"],
    ["end4-screenshot", "end4-pC: Screenshot region", "Meta+Shift+S", "screenshot"],
    ["end4-clipboard", "end4-pC: Clipboard history", "Meta+V", "clipboard"],
    ["end4-lock", "end4-pC: Lock screen", "Meta+L", "lock"]
];
for (let i = 0; i < shortcuts.length; i++) {
    try {
        const entry = shortcuts[i];
        registerShortcut(entry[0], entry[1], entry[2], function () {
            sendShortcut(entry[3]);
        });
    } catch (e) {
        console.warn("[end4-pC bridge] shortcut failed: " + e);
    }
}

// Move active window to desktop 1..9 (Meta+Shift+1..9).
// KWin/KGlobalAccel delivers the shifted symbol rather than Meta+Shift+Digit
// on standard layouts (e.g. Shift+1 -> "!"); end4-kwin-bridge augments these
// with dead-key (br-abnt2 Shift+6) and Meta+Shift+Digit fallback bindings.
const moveDesktopKeys = [
    "Meta+!",
    "Meta+@",
    "Meta+#",
    "Meta+$",
    "Meta+%",
    "Meta+^",
    "Meta+&",
    "Meta+*",
    "Meta+("
];
for (let i = 0; i < moveDesktopKeys.length; i++) {
    const desktopNum = i + 1;
    try {
        registerShortcut(
            "end4-move-desktop-" + desktopNum,
            "end4-pC: Move window to desktop " + desktopNum,
            moveDesktopKeys[i],
            function () {
                moveActiveWindowToDesktop(desktopNum);
            }
        );
    } catch (e) {
        console.warn("[end4-pC bridge] move shortcut failed: " + e);
    }
}

push();
console.info("[end4-pC bridge] KWin script loaded");
