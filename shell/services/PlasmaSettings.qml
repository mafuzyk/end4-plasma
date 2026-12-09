pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Plasma settings shared by the native cards in the Plasma group.
 *
 * The helper script is the only writer: this service implements the
 * Read -> Draft -> Apply -> Re-read cycle. Cards call refresh() when they are
 * created (only on KWin), and refresh only ever runs `read`, so opening the
 * settings page never changes config.
 */
Singleton {
    id: root

    readonly property string helper: "end4-plasma-settings"

    property bool loaded: false
    property bool busy: false
    property string pendingDomain: ""
    property string lastError: ""
    property string capturedStdout: ""
    property string capturedStderr: ""

    property var snapshot: ({ desktops: {}, keyboard: {}, cursor: {}, pointer: {}, effects: {}, nightLight: {}, idleLock: {}, power: {}, displays: {} })
    property var draft: ({ desktops: {}, keyboard: {}, cursor: {}, pointer: {}, effects: {}, nightLight: {}, idleLock: {}, power: {}, displays: {} })

    readonly property var draftKeys: ({
        desktops: ["count", "rows"],
        keyboard: ["repeatDelay", "repeatRate", "numLock", "activeLayout"],
        cursor: ["theme", "size"],
        // The selected device is not part of the saved state: switching it
        // only reloads the draft from that device's snapshot.
        pointer: ["accel", "flat", "naturalScroll", "leftHanded", "tapToClick", "disableWhileTyping"],
        effects: ["blur", "animationSpeed", "borderSize"],
        nightLight: ["active", "mode", "nightTemperature", "dayTemperature"],
        idleLock: ["autolock", "lockOnResume", "timeoutMinutes"],
        power: ["currentProfile", "acSuspendMinutes", "acSuspendAction"],
        // Displays draft one enabled output at a time; mode/scale apply through
        // the transactional helper so an unconfirmed change auto-reverts.
        displays: ["outputId", "modeId", "scale"]
    })

    signal applied(string domain)
    signal failed(string domain, string message)

    readonly property var pendingRollback: root.snapshot.displays?.pendingRollback ?? null
    readonly property var pendingDisplayRollback: root.pendingRollback
    // Displays are locked while a helper call is in flight or while an
    // unconfirmed change is waiting for Keep/Revert.
    readonly property bool displayInteractionLocked: root.busy || root.pendingDisplayRollback !== null
    property double clockNowMs: Date.now()
    property bool rollbackRefreshArmed: false
    property double rollbackRetryAtMs: 0
    readonly property int rollbackSecondsLeft: root.pendingRollback
        ? Math.max(0, Math.ceil(Number(root.pendingRollback.expiresAt) - root.clockNowMs / 1000))
        : 0

    function clone(value) {
        return JSON.parse(JSON.stringify(value ?? {}));
    }

    function editable(domain, state) {
        const value = state ?? {};
        if (domain === "desktops")
            return { count: value.count ?? 1, rows: value.rows ?? 1 };
        if (domain === "keyboard")
            return {
                repeatDelay: value.repeatDelay ?? 600,
                repeatRate: value.repeatRate ?? 25,
                numLock: value.numLock ?? 2,
                activeLayout: value.activeLayout ?? -1
            };
        if (domain === "pointer")
            return root.pointerEditable(value.devices ?? [], root.draft.pointer?.device ?? "");
        if (domain === "effects")
            return {
                blur: value.blurEnabled === true,
                animationSpeed: Number(value.animationSpeed ?? 1),
                borderSize: value.borderSize ?? "Normal"
            };
        if (domain === "nightLight")
            return {
                active: value.active === true,
                mode: value.mode ?? "DarkLight",
                nightTemperature: value.nightTemperature ?? 4500,
                dayTemperature: value.dayTemperature ?? 6500
            };
        if (domain === "idleLock")
            return {
                autolock: value.autolock !== false,
                lockOnResume: value.lockOnResume !== false,
                timeoutMinutes: Number(value.timeoutMinutes ?? 5)
            };
        if (domain === "power")
            return {
                currentProfile: String(value.currentProfile ?? ""),
                acSuspendMinutes: Number(value.acSuspendMinutes ?? 0),
                acSuspendAction: Number(value.acSuspendAction ?? 0)
            };
        if (domain === "displays")
            return root.displayEditable(value);
        return { theme: value.theme ?? "", size: value.size ?? 24 };
    }

    function visibleDisplayOutputs(outputs) {
        return (outputs ?? []).filter(output => output.enabled === true && (output.modes?.length ?? 0) > 0);
    }

    function displayEditable(state) {
        const outputs = root.visibleDisplayOutputs(state?.outputs ?? []);
        const previous = root.draft?.displays?.outputId ?? -1;
        const selected = outputs.find(output => output.id === previous) ?? outputs[0] ?? null;
        if (!selected)
            return { outputId: -1, modeId: "", scale: 1 };
        return {
            outputId: selected.id,
            modeId: String(selected.currentModeId ?? selected.modes?.[0]?.id ?? ""),
            scale: Number(selected.scale ?? 1)
        };
    }

    function selectDisplayOutput(outputId) {
        if (root.displayInteractionLocked)
            return;
        const outputs = root.visibleDisplayOutputs(root.snapshot.displays?.outputs ?? []);
        const selected = outputs.find(output => output.id === outputId);
        if (!selected)
            return;
        const next = root.clone(root.draft);
        next.displays = {
            outputId: selected.id,
            modeId: String(selected.currentModeId ?? selected.modes?.[0]?.id ?? ""),
            scale: Number(selected.scale ?? 1)
        };
        root.draft = next;
    }

    function displayScaleOptions(scale) {
        const presets = [1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 3];
        const current = Number(scale ?? 1);
        const values = presets.slice();
        if (Number.isFinite(current) && !values.some(value => Math.abs(value - current) < 0.001))
            values.push(current);
        return values.sort((a, b) => a - b);
    }

    function pointerEditable(devices, sysName) {
        const list = devices ?? [];
        const device = list.find(item => item.sysName === sysName) ?? list[0] ?? ({});
        return {
            device: device.sysName ?? "",
            accel: Number(device.pointerAcceleration ?? 0),
            flat: device.pointerAccelerationProfileFlat === true,
            naturalScroll: device.naturalScroll === true,
            leftHanded: device.leftHanded === true,
            tapToClick: device.tapToClick === true,
            disableWhileTyping: device.disableWhileTyping === true
        };
    }

    function selectPointerDevice(sysName) {
        if (root.busy && root.pendingDomain === "pointer")
            return;
        const devices = root.snapshot.pointer?.devices ?? [];
        if (!devices.some(device => device.sysName === sysName))
            return;
        const next = root.clone(root.draft);
        next.pointer = root.pointerEditable(devices, sysName);
        root.draft = next;
    }

    function dirty(domain) {
        if (!root.loaded)
            return false;
        const keys = root.draftKeys[domain] ?? [];
        const current = root.draft[domain] ?? {};
        const saved = root.editable(domain, root.snapshot[domain]);
        for (let index = 0; index < keys.length; index++) {
            const key = keys[index];
            if (current[key] !== saved[key])
                return true;
        }
        return false;
    }

    function setDraft(domain, key, value) {
        if (root.busy && root.pendingDomain === domain)
            return;
        if (domain === "displays" && root.displayInteractionLocked)
            return;
        if (!(root.draftKeys[domain] ?? []).includes(key))
            return;
        const next = root.clone(root.draft);
        next[domain] = Object.assign({}, next[domain] ?? {}, { [key]: value });
        root.draft = next;
    }

    function resetDraft(domain) {
        const next = root.clone(root.draft);
        next[domain] = root.editable(domain, root.snapshot[domain]);
        root.draft = next;
    }

    function applyState(state, appliedDomain) {
        const nextSnapshot = Object.assign({ desktops: {}, keyboard: {}, cursor: {}, pointer: {}, effects: {}, nightLight: {}, idleLock: {}, power: {}, displays: {} }, state ?? {});
        const domains = Object.keys(root.draftKeys);
        const preserve = {};
        for (let index = 0; index < domains.length; index++) {
            const domain = domains[index];
            preserve[domain] = root.loaded && domain !== appliedDomain && root.dirty(domain);
        }
        root.snapshot = nextSnapshot;
        const nextDraft = {};
        for (let index = 0; index < domains.length; index++) {
            const domain = domains[index];
            nextDraft[domain] = preserve[domain]
                ? root.clone(root.draft[domain])
                : root.editable(domain, nextSnapshot[domain]);
        }
        root.draft = nextDraft;
        root.loaded = true;
        root.rollbackRefreshArmed = false;
        root.rollbackRetryAtMs = 0;
        root.clockNowMs = Date.now();
    }

    function refresh() {
        if (root.busy)
            return;
        root.request("read", [], "");
    }

    function apply(domain) {
        if (root.busy || !root.dirty(domain))
            return;
        if (domain === "displays" && root.displayInteractionLocked)
            return;
        const value = root.draft[domain] ?? {};
        if (domain === "desktops") {
            root.request("apply-desktops", ["--count", String(value.count), "--rows", String(value.rows)], domain);
        } else if (domain === "keyboard") {
            const saved = root.editable("keyboard", root.snapshot.keyboard);
            const args = [
                "--repeat-delay", String(value.repeatDelay),
                "--repeat-rate", String(value.repeatRate),
                "--numlock", String(value.numLock)
            ];
            if (value.activeLayout !== saved.activeLayout && value.activeLayout >= 0)
                args.push("--layout", String(value.activeLayout));
            root.request("apply-keyboard", args, domain);
        } else if (domain === "cursor") {
            root.request("apply-cursor", ["--theme", String(value.theme), "--size", String(value.size)], domain);
        } else if (domain === "pointer") {
            const saved = root.editable("pointer", root.snapshot.pointer);
            const devices = root.snapshot.pointer?.devices ?? [];
            const device = devices.find(item => item.sysName === value.device) ?? ({});
            const args = ["--device", String(value.device)];
            if (value.accel !== saved.accel)
                args.push("--accel", String(value.accel));
            if (value.flat !== saved.flat)
                args.push("--flat", value.flat ? "true" : "false");
            if (value.naturalScroll !== saved.naturalScroll)
                args.push("--natural-scroll", value.naturalScroll ? "true" : "false");
            if (value.leftHanded !== saved.leftHanded)
                args.push("--left-handed", value.leftHanded ? "true" : "false");
            if (device.touchpad === true) {
                if (value.tapToClick !== saved.tapToClick)
                    args.push("--tap-to-click", value.tapToClick ? "true" : "false");
                if (value.disableWhileTyping !== saved.disableWhileTyping)
                    args.push("--disable-while-typing", value.disableWhileTyping ? "true" : "false");
            }
            root.request("apply-pointer", args, domain);
        } else if (domain === "effects") {
            const saved = root.editable("effects", root.snapshot.effects);
            const args = [];
            if (value.blur !== saved.blur)
                args.push("--blur", value.blur ? "true" : "false");
            if (value.animationSpeed !== saved.animationSpeed)
                args.push("--animation-speed", String(value.animationSpeed));
            if (value.borderSize !== saved.borderSize)
                args.push("--border-size", String(value.borderSize));
            if (args.length > 0)
                root.request("apply-effects", args, domain);
        } else if (domain === "nightLight") {
            const saved = root.editable("nightLight", root.snapshot.nightLight);
            const args = [];
            if (value.active !== saved.active)
                args.push("--active", value.active ? "true" : "false");
            if (value.mode !== saved.mode)
                args.push("--mode", String(value.mode));
            if (value.nightTemperature !== saved.nightTemperature)
                args.push("--night-temp", String(value.nightTemperature));
            if (value.dayTemperature !== saved.dayTemperature)
                args.push("--day-temp", String(value.dayTemperature));
            if (args.length > 0)
                root.request("apply-night-light", args, domain);
        } else if (domain === "idleLock") {
            const saved = root.editable("idleLock", root.snapshot.idleLock);
            const args = [];
            if (value.autolock !== saved.autolock)
                args.push("--autolock", value.autolock ? "true" : "false");
            if (value.lockOnResume !== saved.lockOnResume)
                args.push("--lock-on-resume", value.lockOnResume ? "true" : "false");
            if (value.timeoutMinutes !== saved.timeoutMinutes)
                args.push("--timeout", String(value.timeoutMinutes));
            if (args.length > 0)
                root.request("apply-idle-lock", args, domain);
        } else if (domain === "power") {
            const saved = root.editable("power", root.snapshot.power);
            const args = [];
            if (value.currentProfile !== saved.currentProfile)
                args.push("--profile", String(value.currentProfile));
            if (value.acSuspendMinutes !== saved.acSuspendMinutes)
                args.push("--ac-suspend-minutes", String(value.acSuspendMinutes));
            if (value.acSuspendAction !== saved.acSuspendAction)
                args.push("--ac-suspend-action", String(value.acSuspendAction));
            if (args.length > 0)
                root.request("apply-power", args, domain);
        } else if (domain === "displays") {
            if (Number(value.outputId) < 0 || !value.modeId)
                return;
            root.request("apply-display", [
                "--output", String(value.outputId),
                "--mode", String(value.modeId),
                "--scale", String(value.scale)
            ], domain);
        }
    }

    function confirmDisplay() {
        const token = root.pendingRollback?.token ?? "";
        if (!token || root.busy)
            return;
        root.request("confirm-display", ["--token", token], "displays");
    }

    function revertDisplay() {
        const token = root.pendingRollback?.token ?? "";
        if (!token || root.busy)
            return;
        root.request("revert-display", ["--token", token], "displays");
    }

    function request(action, args, domain) {
        root.busy = true;
        root.pendingDomain = domain;
        root.lastError = "";
        root.capturedStdout = "";
        root.capturedStderr = "";
        proc.command = [root.helper, action].concat(args ?? []);
        proc.running = true;
        timeout.restart();
    }

    function finish(exitCode, stdoutText, stderrText) {
        if (!root.busy)
            return;
        root.busy = false;
        timeout.stop();
        const domain = root.pendingDomain;
        root.pendingDomain = "";
        let payload = null;
        try {
            payload = JSON.parse(stdoutText);
        } catch (error) {
            payload = null;
        }
        // The helper prints its error payload on stderr, so unwrap it there
        // too instead of showing raw JSON in the card.
        let errorPayload = null;
        try {
            errorPayload = JSON.parse(stderrText);
        } catch (error) {
            errorPayload = null;
        }
        if (exitCode !== 0 || !payload || payload.ok === false) {
            const message = payload && payload.error
                ? payload.error
                : errorPayload && errorPayload.error
                    ? errorPayload.error
                    : (stderrText.trim().length > 0 ? stderrText.trim() : "helper exited with " + exitCode);
            root.lastError = message;
            // A failed read is not an apply failure: name it so cards can
            // ignore it while still showing the message. When the read was the
            // post-expiry refresh, allow a later retry instead of staying armed
            // forever with a stale rollback banner.
            if (domain === "" && root.rollbackRefreshArmed)
                root.rollbackRetryAtMs = Date.now() + 2000;
            root.failed(domain === "" ? "read" : domain, message);
            return;
        }
        root.applyState(payload.state, domain);
        if (domain !== "")
            root.applied(domain);
    }

    Process {
        id: proc
        command: []
        stdout: StdioCollector {
            id: stdoutCollector
            onStreamFinished: root.capturedStdout = text
        }
        stderr: StdioCollector {
            id: stderrCollector
            onStreamFinished: root.capturedStderr = text
        }
        onExited: (exitCode, exitStatus) => Qt.callLater(() => root.finish(exitCode, root.capturedStdout, root.capturedStderr))
    }

    // Drives the rollback banner countdown and re-reads once it expires so the
    // card reflects the watchdog's automatic restore.
    Timer {
        id: rollbackClock
        interval: 250
        repeat: true
        running: root.pendingRollback !== null
        onTriggered: {
            root.clockNowMs = Date.now();
            if (root.rollbackSecondsLeft > 0 || root.busy)
                return;
            if (root.rollbackRefreshArmed && Date.now() < root.rollbackRetryAtMs)
                return;
            root.rollbackRefreshArmed = true;
            root.refresh();
        }
    }

    Timer {
        id: timeout
        interval: 8000
        repeat: false
        onTriggered: {
            if (!root.busy)
                return;
            proc.running = false;
            root.busy = false;
            root.lastError = "Plasma settings helper did not respond";
            root.failed(root.pendingDomain, root.lastError);
            root.pendingDomain = "";
        }
    }
}
