// Focused tests for the Plasma settings group (KDE deep links + native cards).
// Run with:
//   node --test shell/tests/plasma_settings/plasma-settings.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const source = fs.readFileSync(
    path.join(__dirname, "../../modules/ii/settings/plasmaSettings.js"),
    "utf8"
).replace(/^\s*\.pragma[^\n]*\n/gm, "");

const moduleShim = { exports: {} };
new Function("module", source + "\nmodule.exports = { cards, kcmIds, powerCards, powerKcmIds, windowCards };")(moduleShim);
const { cards, kcmIds, powerCards, powerKcmIds, windowCards } = moduleShim.exports;

const identity = value => value;

function read(relative) {
    return fs.readFileSync(path.join(__dirname, "../../..", relative), "utf8");
}

test("the Plasma group keeps the KCM fallbacks for workspaces and input", () => {
    assert.deepEqual(kcmIds(), [
        "kcm_kwin_virtualdesktops",
        "kcm_kwin_effects",
        "kcm_keyboard",
        "kcm_mouse",
        "kcm_touchpad",
        "kcm_keys"
    ]);
});

test("the tiling card is an honest Desktop Effects fallback", () => {
    const tiling = cards(identity).find(card => card.key === "kde:kcm_kwin_effects:tileseditor");
    assert.ok(tiling, "tiling card is present");
    assert.equal(tiling.kcm, "kcm_kwin_effects");
    assert.match(tiling.subtitle, /Tiling Editor/);
    assert.ok(!kcmIds().includes("kcm_kwin_tiling"), "no invented tiling KCM");
});

test("native Plasma cards cover every writable domain", () => {
    const native = [...cards(identity), ...powerCards(identity), ...windowCards(identity)].filter(card => card.type === "plasma");
    assert.deepEqual(
        native.map(card => card.domain).sort(),
        ["cursor", "desktops", "displays", "effects", "idleLock", "keyboard", "nightLight", "pointer", "power"]
    );
    for (const card of native) {
        assert.ok(card.kcm.startsWith("kcm_"), card.key + " keeps a System Settings fallback");
        assert.ok(card.title.length > 0, card.key + " has a title");
        assert.ok(card.subtitle.length > 0, card.key + " has a subtitle");
        assert.ok(card.icon.length > 0, card.key + " has an icon");
        assert.ok(card.kw.includes("plasma"), card.key + " is searchable");
    }
});

test("each KCM deep link appears once per Plasma group", () => {
    const groups = { input: cards(identity), power: powerCards(identity), windows: windowCards(identity) };
    for (const [name, list] of Object.entries(groups)) {
        const kcms = list.map(card => card.kcm);
        assert.equal(new Set(kcms).size, kcms.length, name + " group links each KCM once");
    }
});

test("every Plasma card is complete and has a unique key", () => {
    const list = [...cards(identity), ...powerCards(identity), ...windowCards(identity)];
    const keys = new Set();
    for (const card of list) {
        assert.ok(card.type === "kde" || card.type === "plasma", card.key + " has a known type");
        assert.ok(card.kcm.startsWith("kcm_"), card.key + " has a KCM id");
        assert.ok(card.title.length > 0, card.key + " has a title");
        assert.ok(card.subtitle.length > 0, card.key + " has a subtitle");
        assert.ok(card.icon.length > 0, card.key + " has an icon");
        assert.ok(card.kw.includes("plasma"), card.key + " is searchable");
        assert.ok(!card.key.includes("hyprland"), card.key + " is not a Hyprland control");
        assert.ok(!keys.has(card.key), card.key + " is unique");
        keys.add(card.key);
    }
});

test("translations are applied to every visible label", () => {
    for (const card of [...cards(value => "tx:" + value), ...powerCards(value => "tx:" + value), ...windowCards(value => "tx:" + value)]) {
        assert.match(card.title, /^tx:/);
        assert.match(card.subtitle, /^tx:/);
    }
});

test("the idle group links KScreenLocker and PowerDevil", () => {
    assert.deepEqual(powerKcmIds(), [
        "kcm_screenlocker",
        "kcm_powerdevilprofilesconfig"
    ]);
});

test("idle links are native KScreenLocker and PowerDevil cards with KCM fallbacks", () => {
    const list = powerCards(identity);
    assert.equal(list.length, 2);
    const keys = new Set(cards(identity).map(card => card.key));
    for (const card of list) {
        assert.equal(card.type, "plasma", card.key + " is a native card");
        assert.match(card.key, /^plasma:/);
        assert.ok(card.domain === "idleLock" || card.domain === "power");
        assert.ok(card.kcm.startsWith("kcm_"), card.key + " has a KCM fallback");
        assert.ok(card.title.length > 0, card.key + " has a title");
        assert.ok(card.subtitle.length > 0, card.key + " has a subtitle");
        assert.ok(card.icon.length > 0, card.key + " has an icon");
        assert.ok(card.kw.includes("plasma"), card.key + " is searchable");
        assert.ok(!card.key.includes("hyprland"), card.key + " is not a Hyprland control");
        assert.ok(!keys.has(card.key), card.key + " does not collide with the input links");
        keys.add(card.key);
    }
});

test("displays replace the KScreen KCM link in place and expose transactional edits", () => {
    const displays = windowCards(identity).find(card => card.kcm === "kcm_kscreen");
    assert.ok(displays, "the KScreen fallback is still present");
    assert.equal(displays.type, "plasma");
    assert.equal(displays.domain, "displays");
    assert.equal(displays.key, "plasma:displays");
    assert.match(displays.subtitle, /auto-rollback/);
});

test("the catalog keeps the Plasma group on KWin and the Hyprland idle group filtered", () => {
    const catalog = read("shell/modules/ii/settings/DashboardSettingsCatalog.qml");
    assert.match(catalog, /page: Translation\.tr\("Plasma"\), title: Translation\.tr\("Workspaces & input"\), icon: "keyboard", when: "kwin", cards: PlasmaSettings\.cards\(Translation\.tr\)/);
    assert.match(catalog, /page: Translation\.tr\("Plasma"\), title: Translation\.tr\("Idle & power"\), icon: "bedtime", when: "kwin", cards: PlasmaSettings\.powerCards\(Translation\.tr\)/);
    assert.match(catalog, /page: Translation\.tr\("Plasma"\), title: Translation\.tr\("Windows & display"\), icon: "desktop_windows", when: "kwin", cards: PlasmaSettings\.windowCards\(Translation\.tr\)/);
    assert.match(catalog, /title: Translation\.tr\("Idle"\), icon: "bedtime", when: "hyprland", cards:/);
});

test("the settings page renders native Plasma cards through their own component", () => {
    const page = read("shell/modules/ii/settings/DashboardSettingsPage.qml");
    assert.match(page, /modelData\.type === "plasma" \? plasmaComponent/);
    assert.match(page, /id: plasmaComponent[\s\S]{0,200}DashboardPlasmaCard \{/);
});

test("opening the Plasma settings page only reads config", () => {
    const service = read("shell/services/PlasmaSettings.qml");
    const card = read("shell/modules/ii/settings/DashboardPlasmaCard.qml");
    assert.match(card, /Component\.onCompleted: PlasmaSettings\.refresh\(\)/);
    assert.doesNotMatch(service, /Component\.onCompleted:[^\n]*apply/);
    assert.match(service, /function refresh\(\)[\s\S]{0,200}root\.request\("read"/);
});

function loadPlasmaSettingsService() {
    const qml = read("shell/services/PlasmaSettings.qml");
    const extractFn = name => {
        const match = qml.match(new RegExp(`function ${name}\\([^)]*\\) \\{[\\s\\S]*?\\n    \\}`));
        assert.ok(match, `expected function ${name} in PlasmaSettings.qml`);
        return match[0].replace(/^function\s+/, "");
    };
    const root = {
        loaded: false,
        busy: false,
        pendingDomain: "",
        lastError: "",
        snapshot: { desktops: {}, keyboard: {}, cursor: {}, pointer: {}, effects: {}, nightLight: {}, idleLock: {}, power: {}, displays: {} },
        draft: { desktops: {}, keyboard: {}, cursor: {}, pointer: {}, effects: {}, nightLight: {}, idleLock: {}, power: {}, displays: {} },
        draftKeys: {
            desktops: ["count", "rows"],
            keyboard: ["repeatDelay", "repeatRate", "numLock", "activeLayout"],
            cursor: ["theme", "size"],
            pointer: ["accel", "flat", "naturalScroll", "leftHanded", "tapToClick", "disableWhileTyping"],
            effects: ["blur", "animationSpeed", "borderSize"],
            nightLight: ["active", "mode", "nightTemperature", "dayTemperature"],
            idleLock: ["autolock", "lockOnResume", "timeoutMinutes"],
            power: ["currentProfile", "acSuspendMinutes", "acSuspendAction"],
            displays: ["outputId", "modeId", "scale"]
        },
        requests: [],
        appliedCalls: [],
        failedCalls: [],
        rollbackRefreshArmed: false,
        rollbackRetryAtMs: 0,
        clockNowMs: 0,
        get pendingRollback() {
            return this.snapshot.displays?.pendingRollback ?? null;
        },
        get pendingDisplayRollback() {
            return this.pendingRollback;
        },
        get displayInteractionLocked() {
            return this.busy || this.pendingDisplayRollback !== null;
        },
        get rollbackSecondsLeft() {
            return this.pendingRollback
                ? Math.max(0, Math.ceil(Number(this.pendingRollback.expiresAt) - this.clockNowMs / 1000))
                : 0;
        },
        request(action, args, domain) {
            this.requests.push({ action, args, domain });
            this.busy = true;
            this.pendingDomain = domain;
        },
        applied(domain) { this.appliedCalls.push(domain); },
        failed(domain, message) { this.failedCalls.push([domain, message]); }
    };
    const methodsSrc = [
        "clone",
        "editable",
        "pointerEditable",
        "selectPointerDevice",
        "visibleDisplayOutputs",
        "displayEditable",
        "selectDisplayOutput",
        "displayScaleOptions",
        "dirty",
        "setDraft",
        "resetDraft",
        "applyState",
        "apply",
        "confirmDisplay",
        "revertDisplay",
        "finish"
    ].map(extractFn).join(",\n");
    const timeout = { stop() {} };
    const factory = new Function("root", "timeout", `return {\n${methodsSrc}\n};`);
    Object.assign(root, factory(root, timeout));
    return root;
}

test("PlasmaSettings preserves dirty drafts in other domains across apply rereads and refresh", () => {
    const svc = loadPlasmaSettingsService();
    assert.equal(svc.dirty("desktops"), false, "clean before initial snapshot loads");

    const initialState = {
        desktops: { count: 2, rows: 1, desktops: ["One", "Two"] },
        keyboard: { repeatDelay: 600, repeatRate: 25, numLock: 2, activeLayout: 0 },
        cursor: { theme: "breeze_cursors", size: 24 }
    };
    svc.applyState(initialState, "");
    assert.equal(svc.loaded, true);
    assert.equal(svc.dirty("desktops"), false);
    assert.equal(svc.dirty("keyboard"), false);
    assert.equal(svc.dirty("cursor"), false);

    // User edits both keyboard and desktops, leaving cursor clean.
    svc.setDraft("keyboard", "repeatDelay", 350);
    svc.setDraft("desktops", "count", 4);
    assert.equal(svc.dirty("keyboard"), true);
    assert.equal(svc.dirty("desktops"), true);

    // Simulate applying desktops: finish() receives full reread state with external cursor update.
    svc.busy = true;
    svc.pendingDomain = "desktops";
    svc.finish(0, JSON.stringify({
        ok: true,
        state: {
            desktops: { count: 4, rows: 1, desktops: ["One", "Two", "Desktop 3", "Desktop 4"] },
            keyboard: { repeatDelay: 600, repeatRate: 25, numLock: 2, activeLayout: 0 },
            cursor: { theme: "breeze_cursors", size: 32 }
        }
    }), "");

    assert.equal(svc.dirty("desktops"), false, "applied domain refreshes from snapshot");
    assert.equal(svc.draft.desktops.count, 4);
    assert.equal(svc.dirty("keyboard"), true, "dirty draft in keyboard is preserved");
    assert.equal(svc.draft.keyboard.repeatDelay, 350);
    assert.equal(svc.dirty("cursor"), false, "clean domain picks up reread state");
    assert.equal(svc.draft.cursor.size, 32);
    assert.deepEqual(svc.appliedCalls, ["desktops"]);

    // Simulate a background refresh while keyboard is still dirty.
    svc.busy = true;
    svc.pendingDomain = "";
    svc.finish(0, JSON.stringify({
        ok: true,
        state: {
            desktops: { count: 5, rows: 2 },
            keyboard: { repeatDelay: 600, repeatRate: 25, numLock: 2, activeLayout: 0 },
            cursor: { theme: "breeze_cursors", size: 32 }
        }
    }), "");

    assert.equal(svc.draft.keyboard.repeatDelay, 350, "refresh keeps dirty keyboard draft");
    assert.equal(svc.draft.desktops.count, 5, "refresh updates clean desktops domain");
});

// Backend `read` payload for the three Phase 2.2 domains, including a mouse and
// a touchpad so the pointer card can exercise both flag sets.
const READ_STATE = {
    desktops: { count: 2, rows: 1, desktops: ["One", "Two"] },
    keyboard: { repeatDelay: 600, repeatRate: 25, numLock: 2, activeLayout: 0 },
    cursor: { theme: "breeze_cursors", size: 24 },
    pointer: {
        source: "dbus",
        devices: [
            {
                sysName: "event3", name: "Mouse", touchpad: false,
                pointerAcceleration: 0, pointerAccelerationProfileFlat: false,
                naturalScroll: false, leftHanded: false, isVirtual: false
            },
            {
                sysName: "event7", name: "Touchpad", touchpad: true,
                pointerAcceleration: 0.2, pointerAccelerationProfileFlat: true,
                naturalScroll: true, leftHanded: false, isVirtual: false,
                tapToClick: false, disableWhileTyping: true
            }
        ]
    },
    effects: { blurEnabled: true, animationSpeed: 1, borderSize: "Normal" },
    nightLight: {
        available: true, active: false, mode: "Automatic",
        nightTemperature: 4500, dayTemperature: 6500,
        running: false, currentTemperature: 0
    },
    idleLock: { autolock: true, lockOnResume: false, timeoutMinutes: 5 },
    power: {
        currentProfile: "balanced",
        profileChoices: ["power-saver", "balanced", "performance"],
        powerState: "AC",
        acSuspendMinutes: 0,
        acSuspendAction: 0
    },
    displays: {
        source: "kscreen-doctor",
        pendingRollback: null,
        outputs: [
            {
                id: 7, name: "DP-1", enabled: true, connected: true,
                currentModeId: "m2",
                modes: [
                    { id: "m2", width: 2560, height: 1440, refreshRate: 143.856 },
                    { id: "m1", width: 1920, height: 1080, refreshRate: 60 }
                ],
                width: 2560, height: 1440, refreshRate: 143.856,
                scale: 1.5, x: 0, y: 0, brightness: 0.5, ddcCiAllowed: false
            },
            {
                id: 9, name: "HDMI-A-1", enabled: true, connected: true,
                currentModeId: "h1",
                modes: [
                    { id: "h1", width: 1920, height: 1080, refreshRate: 60 }
                ],
                width: 1920, height: 1080, refreshRate: 60,
                scale: 1.25, x: -1920, y: 0, brightness: null, ddcCiAllowed: false
            },
            {
                id: 11, name: "DP-2", enabled: false, connected: true,
                currentModeId: "", modes: [],
                width: 0, height: 0, refreshRate: 0,
                scale: 1, x: 0, y: 0, brightness: null, ddcCiAllowed: false
            }
        ]
    }
};

function readyService() {
    const svc = loadPlasmaSettingsService();
    svc.applyState(JSON.parse(JSON.stringify(READ_STATE)), "");
    return svc;
}

test("pointer drafts are clean until a field changes and only send changed flags", () => {
    const svc = readyService();
    assert.equal(svc.draft.pointer.device, "event3", "first device is selected by default");
    assert.equal(svc.dirty("pointer"), false);

    svc.setDraft("pointer", "naturalScroll", true);
    assert.equal(svc.dirty("pointer"), true);
    svc.apply("pointer");
    assert.deepEqual(svc.requests, [{
        action: "apply-pointer",
        args: ["--device", "event3", "--natural-scroll", "true"],
        domain: "pointer"
    }]);
});

test("selecting a touchpad reloads its draft and sends touchpad flags", () => {
    const svc = readyService();
    svc.selectPointerDevice("event7");
    assert.equal(svc.draft.pointer.device, "event7");
    assert.equal(svc.draft.pointer.accel, 0.2);
    assert.equal(svc.dirty("pointer"), false, "switching devices is not an edit");

    svc.selectPointerDevice("missing-device");
    assert.equal(svc.draft.pointer.device, "event7", "unknown devices are ignored");

    svc.setDraft("pointer", "tapToClick", true);
    svc.apply("pointer");
    assert.deepEqual(svc.requests[0].args, ["--device", "event7", "--tap-to-click", "true"]);
});

test("a mouse never sends touchpad-only flags", () => {
    const svc = readyService();
    svc.setDraft("pointer", "tapToClick", true);
    svc.setDraft("pointer", "disableWhileTyping", true);
    svc.apply("pointer");
    assert.deepEqual(svc.requests[0].args, ["--device", "event3"]);
});

test("effects drafts map the backend blurEnabled field and apply all three values", () => {
    const svc = readyService();
    assert.equal(svc.draft.effects.blur, true);
    assert.equal(svc.dirty("effects"), false);

    svc.setDraft("effects", "blur", false);
    svc.setDraft("effects", "animationSpeed", 0.5);
    svc.setDraft("effects", "borderSize", "Large");
    svc.apply("effects");
    assert.deepEqual(svc.requests[0].args,
        ["--blur", "false", "--animation-speed", "0.5", "--border-size", "Large"]);

    const applied = JSON.parse(JSON.stringify(READ_STATE));
    applied.effects = { blurEnabled: false, animationSpeed: 0.5, borderSize: "Large" };
    svc.finish(0, JSON.stringify({ ok: true, state: applied }), "");
    assert.equal(svc.dirty("effects"), false);
    assert.equal(svc.draft.effects.animationSpeed, 0.5);
    assert.equal(svc.draft.effects.borderSize, "Large");
    assert.deepEqual(svc.appliedCalls, ["effects"]);
});

test("night light drafts apply only changed fields and block edits while pending", () => {
    const svc = readyService();
    svc.setDraft("nightLight", "active", true);
    svc.setDraft("nightLight", "mode", "Constant");
    svc.setDraft("nightLight", "nightTemperature", 3500);
    svc.apply("nightLight");
    assert.deepEqual(svc.requests[0].args, [
        "--active", "true", "--mode", "Constant", "--night-temp", "3500"
    ]);
    // While nightLight apply is in flight, edits to nightLight are ignored
    svc.setDraft("nightLight", "nightTemperature", 2500);
    assert.equal(svc.draft.nightLight.nightTemperature, 3500);
});

test("a rejected apply surfaces the helper error and keeps the draft dirty", () => {
    const svc = readyService();
    svc.setDraft("nightLight", "nightTemperature", 7000);
    svc.apply("nightLight");
    svc.finish(2, "", JSON.stringify({ ok: false, error: "night temperature must be 1000..6500 K" }));

    assert.equal(svc.busy, false);
    assert.equal(svc.lastError, "night temperature must be 1000..6500 K", "error is unwrapped from the JSON stderr");
    assert.deepEqual(svc.failedCalls, [["nightLight", "night temperature must be 1000..6500 K"]]);
    assert.equal(svc.dirty("nightLight"), true, "failed apply keeps the user's edit");
    assert.equal(svc.draft.nightLight.nightTemperature, 7000);
    assert.deepEqual(svc.appliedCalls, []);
});

test("applying one Phase 2.2 domain preserves dirty drafts in the others", () => {
    const svc = readyService();
    svc.setDraft("effects", "borderSize", "Tiny");
    svc.setDraft("nightLight", "mode", "Constant");
    svc.setDraft("pointer", "leftHanded", true);

    svc.apply("effects");
    const applied = JSON.parse(JSON.stringify(READ_STATE));
    applied.effects = { blurEnabled: true, animationSpeed: 1, borderSize: "Tiny" };
    applied.nightLight.mode = "Times"; // external change from the KCM
    svc.finish(0, JSON.stringify({ ok: true, state: applied }), "");

    assert.equal(svc.dirty("effects"), false, "applied domain refreshes");
    assert.equal(svc.dirty("nightLight"), true, "dirty night light draft survives");
    assert.equal(svc.draft.nightLight.mode, "Constant");
    assert.equal(svc.dirty("pointer"), true, "dirty pointer draft survives");
    assert.equal(svc.draft.pointer.leftHanded, true);
});

test("a failed read is reported as the read domain, not as an apply", () => {
    const svc = readyService();
    svc.busy = true;
    svc.pendingDomain = "";
    svc.finish(1, "", "helper exploded");
    assert.deepEqual(svc.failedCalls, [["read", "helper exploded"]]);
    assert.deepEqual(svc.appliedCalls, []);
    assert.equal(svc.busy, false);
});

test("idle lock drafts map booleans and only send changed fields", () => {
    const svc = readyService();
    assert.equal(svc.draft.idleLock.autolock, true);
    assert.equal(svc.draft.idleLock.lockOnResume, false);
    assert.equal(svc.dirty("idleLock"), false);

    svc.setDraft("idleLock", "autolock", false);
    svc.setDraft("idleLock", "timeoutMinutes", 10);
    assert.equal(svc.dirty("idleLock"), true);
    svc.apply("idleLock");
    assert.deepEqual(svc.requests, [{
        action: "apply-idle-lock",
        args: ["--autolock", "false", "--timeout", "10"],
        domain: "idleLock"
    }]);
});

test("idle lock re-enabling lock on resume sends the true value", () => {
    const svc = readyService();
    svc.setDraft("idleLock", "lockOnResume", true);
    svc.apply("idleLock");
    assert.deepEqual(svc.requests[0].args, ["--lock-on-resume", "true"]);
});

test("power drafts apply profile, action and timeout only when changed", () => {
    const svc = readyService();
    assert.equal(svc.draft.power.currentProfile, "balanced");
    assert.equal(svc.dirty("power"), false);

    svc.setDraft("power", "currentProfile", "performance");
    svc.setDraft("power", "acSuspendMinutes", 20);
    svc.setDraft("power", "acSuspendAction", 8);
    svc.apply("power");
    assert.deepEqual(svc.requests[0].args, [
        "--profile", "performance", "--ac-suspend-minutes", "20", "--ac-suspend-action", "8"
    ]);

    const applied = JSON.parse(JSON.stringify(READ_STATE));
    applied.power = {
        currentProfile: "performance",
        profileChoices: ["power-saver", "balanced", "performance"],
        powerState: "AC",
        acSuspendMinutes: 20,
        acSuspendAction: 8
    };
    svc.finish(0, JSON.stringify({ ok: true, state: applied }), "");
    assert.equal(svc.dirty("power"), false);
    assert.deepEqual(svc.appliedCalls, ["power"]);
});

test("a changed power action alone sends only the action flag", () => {
    const svc = readyService();
    svc.setDraft("power", "acSuspendAction", 1);
    svc.apply("power");
    assert.deepEqual(svc.requests[0].args, ["--ac-suspend-action", "1"]);
});

test("displays draft the first enabled output with its live mode and scale", () => {
    const svc = readyService();
    assert.deepEqual(svc.draftKeys.displays, ["outputId", "modeId", "scale"]);
    assert.equal(svc.draft.displays.outputId, 7, "disabled outputs are skipped");
    assert.equal(svc.draft.displays.modeId, "m2", "current mode is preselected");
    assert.equal(svc.draft.displays.scale, 1.5);
    assert.equal(svc.dirty("displays"), false);
});

test("editing a display sends the validated output, mode and scale", () => {
    const svc = readyService();
    svc.setDraft("displays", "modeId", "m1");
    svc.setDraft("displays", "scale", 1);
    assert.equal(svc.dirty("displays"), true);
    svc.apply("displays");
    assert.deepEqual(svc.requests, [{
        action: "apply-display",
        args: ["--output", "7", "--mode", "m1", "--scale", "1"],
        domain: "displays"
    }]);

    const applied = JSON.parse(JSON.stringify(READ_STATE));
    applied.displays.outputs[0].currentModeId = "m1";
    applied.displays.outputs[0].scale = 1;
    applied.displays.pendingRollback = { token: "t1", outputId: 7, expiresAt: 2000000000 };
    svc.finish(0, JSON.stringify({ ok: true, state: applied }), "");

    assert.equal(svc.dirty("displays"), false, "applied state is clean");
    assert.equal(svc.pendingRollback.token, "t1");
    assert.deepEqual(svc.appliedCalls, ["displays"]);
});

test("switching the display output reloads that output's mode and scale", () => {
    const svc = readyService();
    svc.selectDisplayOutput(9);
    assert.equal(svc.draft.displays.outputId, 9);
    assert.equal(svc.draft.displays.modeId, "h1");
    assert.equal(svc.draft.displays.scale, 1.25);
    assert.equal(svc.dirty("displays"), false, "switching outputs is not an edit");

    svc.selectDisplayOutput(11);
    assert.equal(svc.draft.displays.outputId, 9, "disabled or unknown outputs are ignored");

    svc.setDraft("displays", "scale", 1.5);
    svc.apply("displays");
    assert.deepEqual(svc.requests[0].args, ["--output", "9", "--mode", "h1", "--scale", "1.5"]);
});

test("confirm keeps the pending display change and clear state cancels the banner", () => {
    const svc = readyService();
    svc.applyState(Object.assign(JSON.parse(JSON.stringify(READ_STATE)), {
        displays: Object.assign(JSON.parse(JSON.stringify(READ_STATE.displays)), {
            pendingRollback: { token: "keep-me", outputId: 7, expiresAt: 2000000000 }
        })
    }), "");
    assert.equal(svc.pendingRollback.token, "keep-me");

    svc.confirmDisplay();
    assert.deepEqual(svc.requests, [{
        action: "confirm-display",
        args: ["--token", "keep-me"],
        domain: "displays"
    }]);

    const confirmed = JSON.parse(JSON.stringify(READ_STATE));
    svc.finish(0, JSON.stringify({ ok: true, state: confirmed }), "");
    assert.equal(svc.pendingRollback, null);
});

test("revert restores the prior display change through the helper", () => {
    const svc = readyService();
    svc.applyState(Object.assign(JSON.parse(JSON.stringify(READ_STATE)), {
        displays: Object.assign(JSON.parse(JSON.stringify(READ_STATE.displays)), {
            pendingRollback: { token: "undo-me", outputId: 9, expiresAt: 2000000000 }
        })
    }), "");

    svc.revertDisplay();
    assert.deepEqual(svc.requests, [{
        action: "revert-display",
        args: ["--token", "undo-me"],
        domain: "displays"
    }]);

    const reverted = JSON.parse(JSON.stringify(READ_STATE));
    reverted.displays.outputs[1].scale = 1.25;
    svc.finish(0, JSON.stringify({ ok: true, state: reverted }), "");
    assert.equal(svc.pendingRollback, null);
    assert.equal(svc.draft.displays.outputId, 7, "draft follows the reread snapshot");
});

test("a pending display rollback locks display edits, output switching and apply", () => {
    const svc = readyService();
    svc.snapshot.displays.pendingRollback = { token: "t1", outputId: 7, expiresAt: 2000000000 };
    assert.equal(svc.displayInteractionLocked, true);

    svc.setDraft("displays", "scale", 1.25);
    assert.equal(svc.draft.displays.scale, 1.5, "draft edits are ignored while pending");

    svc.selectDisplayOutput(9);
    assert.equal(svc.draft.displays.outputId, 7, "output switching is ignored while pending");

    svc.draft.displays = { outputId: 7, modeId: "m1", scale: 1 };
    assert.equal(svc.dirty("displays"), true);
    svc.apply("displays");
    assert.equal(svc.requests.length, 0, "apply is blocked while pending");
});

test("a in-flight helper call also locks display edits", () => {
    const svc = readyService();
    svc.busy = true;
    svc.pendingDomain = "effects";

    svc.setDraft("displays", "scale", 1.25);
    assert.equal(svc.draft.displays.scale, 1.5);
    svc.selectDisplayOutput(9);
    assert.equal(svc.draft.displays.outputId, 7);
});

test("a failed post-expiry read keeps the banner and allows a retry", () => {
    const svc = readyService();
    svc.snapshot.displays.pendingRollback = { token: "t1", outputId: 7, expiresAt: 1000 };
    svc.clockNowMs = 1_000_000;
    assert.equal(svc.rollbackSecondsLeft, 0);

    svc.rollbackRefreshArmed = true;
    svc.busy = true;
    svc.pendingDomain = "";
    svc.finish(1, "", "helper exploded");

    assert.equal(svc.pendingRollback.token, "t1", "banner stays until a reread clears it");
    assert.equal(svc.rollbackRefreshArmed, true, "the refresh stays armed");
    assert.ok(svc.rollbackRetryAtMs > Date.now(), "a later retry is scheduled");
    assert.deepEqual(svc.failedCalls, [["read", "helper exploded"]]);
});

test("a successful post-expiry reread clears the rollback banner", () => {
    const svc = readyService();
    svc.snapshot.displays.pendingRollback = { token: "t1", outputId: 7, expiresAt: 1000 };
    svc.clockNowMs = 1_000_000;
    svc.rollbackRefreshArmed = true;
    svc.busy = true;
    svc.pendingDomain = "";

    svc.finish(0, JSON.stringify({ ok: true, state: JSON.parse(JSON.stringify(READ_STATE)) }), "");

    assert.equal(svc.pendingRollback, null);
    assert.equal(svc.rollbackRefreshArmed, false);
    assert.equal(svc.rollbackRetryAtMs, 0);
});

test("idle lock and power drafts survive an unrelated apply reread", () => {
    const svc = readyService();
    svc.setDraft("idleLock", "timeoutMinutes", 15);
    svc.setDraft("power", "acSuspendAction", 2);
    svc.apply("idleLock");

    const applied = JSON.parse(JSON.stringify(READ_STATE));
    applied.idleLock = { autolock: true, lockOnResume: false, timeoutMinutes: 15 };
    applied.power.acSuspendMinutes = 30; // external PowerDevil change
    svc.finish(0, JSON.stringify({ ok: true, state: applied }), "");

    assert.equal(svc.dirty("idleLock"), false);
    assert.equal(svc.dirty("power"), true, "dirty power draft survives");
    assert.equal(svc.draft.power.acSuspendAction, 2);
    assert.equal(svc.draft.power.acSuspendMinutes, 0, "the whole dirty draft is preserved");
});

test("the Plasma service exposes transactional display actions and a rollback countdown", () => {
    const service = read("shell/services/PlasmaSettings.qml");
    assert.match(service, /displays: \["outputId", "modeId", "scale"\]/);
    assert.match(service, /idleLock: \["autolock", "lockOnResume", "timeoutMinutes"\]/);
    assert.match(service, /power: \["currentProfile", "acSuspendMinutes", "acSuspendAction"\]/);
    assert.match(service, /function confirmDisplay\(\)[\s\S]{0,220}confirm-display/);
    assert.match(service, /function revertDisplay\(\)[\s\S]{0,220}revert-display/);
    assert.match(service, /rollbackSecondsLeft/);
    assert.match(service, /running: root\.pendingRollback !== null/);
});

test("the rollback countdown is derived from expiresAt and reaches zero", () => {
    const svc = readyService();
    svc.snapshot.displays.pendingRollback = { token: "t1", outputId: 7, expiresAt: 1000 };
    svc.clockNowMs = 999_000;
    assert.equal(svc.rollbackSecondsLeft, 1);
    svc.clockNowMs = 1_000_000;
    assert.equal(svc.rollbackSecondsLeft, 0);
});

test("the service locks display edits and retries the post-expiry reread", () => {
    const service = read("shell/services/PlasmaSettings.qml");
    assert.match(service, /displayInteractionLocked: root\.busy \|\| root\.pendingDisplayRollback !== null/);
    assert.match(service, /domain === "displays" && root\.displayInteractionLocked/);
    assert.match(service, /rollbackRetryAtMs/);
    assert.match(service, /rollbackRetryAtMs = Date\.now\(\) \+ 2000/);
});

test("the displays card renders the rollback banner with keep and revert actions", () => {
    const card = read("shell/modules/ii/settings/DashboardPlasmaCard.qml");
    assert.match(card, /PlasmaSettings\.rollbackSecondsLeft/);
    assert.match(card, /PlasmaSettings\.confirmDisplay\(\)/);
    assert.match(card, /PlasmaSettings\.revertDisplay\(\)/);
    assert.match(card, /Keep changes \(%1 s\)/);
    assert.match(card, /PlasmaSettings\.resetDraft\(root\.domain\)/);
    assert.match(card, /root\.domain === "displays" && PlasmaSettings\.pendingDisplayRollback !== null/);
});
test("Dashboard Plasma packs native content lanes separately from compact KDE links", () => {
    const page = read("shell/modules/ii/settings/DashboardSettingsPage.qml");
    assert.match(page, /allCards\.every\(e => e\.type === "plasma" \|\| e\.type === "kde"\)/);
    assert.match(page, /native\.map\(e => \(\{ entry: e, w: capacity, h: 1, plasmaLane: true/);
    assert.match(page, /if \(it\.plasmaLane\)[\s\S]{0,420}rowH\[r\] = height/);
    assert.match(page, /onPlasmaContentHeightChanged:[\s\S]{0,450}Qt\.callLater\(root\.recordPlasmaHeight/);
});
test("all Plasma cards size to their content and wrap supporting labels at narrow widths", () => {
    const card = read("shell/modules/ii/settings/DashboardPlasmaCard.qml");
    const config = read("shell/modules/ii/settings/pages/PlasmaConfig.qml");
    assert.match(card, /implicitHeight: cardBody\.implicitHeight \+ root\.cardPadding \* 2/);
    assert.match(card, /component ControlRow: GridLayout[\s\S]{0,100}columns: root\.stackControls \? 1 : 2/);
    assert.match(card, /component RowLabel: StyledText[\s\S]{0,325}wrapMode: Text\.Wrap/);
    assert.match(card, /text: root\.subtitle[\s\S]{0,220}wrapMode: Text\.Wrap/);
    assert.match(config, /page\.width - 32/);
    assert.match(config, /nativeItems: items\.filter\(item => item\.type === "plasma"\)/);
    assert.match(config, /links: sec\.items\.filter\(item => item\.type === "kde"\)/);
});
test("Plasma reuses readable Material surface roles, real toggles and semantic accents", () => {
    const card = read("shell/modules/ii/settings/DashboardPlasmaCard.qml");
    assert.match(card, /tint: root\.featured \? ink\.colPrimaryContainer : ink\.colLayer1/);
    assert.match(card, /onTint: ink\.readableOn\(root\.surface, root\.featured \? ink\.colOnPrimaryContainer : ink\.colOnLayer1\)/);
    const link = read("shell/modules/ii/settings/DashboardKdeLinkCard.qml");
    assert.match(link, /onTint: Appearance\.colors\.readableOn\(root\.surface/);
    const section = read("shell/modules/common/widgets/ContentSection.qml");
    assert.match(section, /property color titleColor: Appearance\.colors\.colOnSecondaryContainer/);
    const config = read("shell/modules/ii/settings/pages/PlasmaConfig.qml");
    assert.match(config, /titleColor: Appearance\.colors\.readableOn\(/);
    assert.match(card, /root\.powerDomain \? ink\.colTertiary/);
    assert.match(card, /component ToggleRow[\s\S]{0,420}StyledSwitch/);
    assert.doesNotMatch(card, /color: root\.onTint\s*\n\s*opacity: 0\./);
});
