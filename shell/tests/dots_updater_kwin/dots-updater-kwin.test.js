// Exercise the QML service's JavaScript with inert substitutes; never run a command.
const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const read = (p) => readFileSync(path.resolve(__dirname, "../..", p), "utf8");

const service = read("services/DotsUpdater.qml");
const guard = (name) => service.match(new RegExp("readonly property bool " + name + ": ([\\s\\S]*?)\\n    readonly property"))[1];
const update = service.match(/^    function runUpdateDots\(\) \{[\s\S]*?^    \}/m)[0];
const reasonKey = service.match(/readonly property string unavailableReason: Translation\.tr\("([^"]+)"\)/)[1];

function dispatch(compositor, env = {}) {
    const calls = [];
    const context = {
        WM: { compositor },
        Quickshell: {
            env: (k) => env[k] ?? "",
            shellPath: (p) => "/sandbox/shell/" + p,
            execDetached: (argv) => calls.push(["command", ...argv])
        },
        Qt: { callLater: () => calls.push(["deferred"]) },
        console: { warn() {} }
    };
    context.root = {};
    for (const name of ["kdeSessionHint", "legacyUpdateSupported", "updateDotsSupported"])
        context.root[name] = vm.runInNewContext(guard(name), context);
    vm.runInNewContext(update + "\nrunUpdateDots();", context);
    return calls;
}

test("KWin starts only the dedicated Plasma updater", () => {
    assert.deepEqual(dispatch("kwin", { XDG_CURRENT_DESKTOP: "KDE" }),
        [["command", "kitty", "--hold", "python3", "/sandbox/shell/scripts/end4-plasma-update.py"]]);
});
test("unknown sessions decline even direct requests", () => {
    assert.deepEqual(dispatch("unknown"), []);
    assert.deepEqual(dispatch(""), []);
});

test("ambiguous session markers cannot select the Hyprland upstream on Plasma", () => {
    assert.deepEqual(dispatch("hyprland", { XDG_CURRENT_DESKTOP: "KDE" }), []);
    assert.deepEqual(dispatch("hyprland", { XDG_SESSION_DESKTOP: "plasmawayland" }), []);
});

test("a Hyprland session keeps the existing dispatch, captured without executing it", () => {
    const calls = dispatch("hyprland", { XDG_CURRENT_DESKTOP: "Hyprland" });
    assert.equal(calls.length, 2);
    assert.deepEqual(calls[0].slice(0, 5), ["command", "kitty", "--hold", "bash", "-c"]);
    assert.match(calls[0][5], /git clone https:\/\/github\.com\/pctrade\/end4-pC\.git/);
    assert.deepEqual(calls[1], ["deferred"]);
});

test("both Update Dots actions use the guard and show the same reason", () => {
    for (const file of ["modules/ii/settings/DashboardHomePage.qml", "modules/ii/settings/pages/About.qml"]) {
        const page = read(file);
        assert.match(page, /enabled: DotsUpdater\.updateDotsSupported[\s\S]{0,440}downAction: \(\) => (?:DotsUpdater\.)?runUpdateDots\(\)/);
        assert.match(page, /visible: !DotsUpdater\.updateDotsSupported\s+text: DotsUpdater\.unavailableReason/);
    }
});

test("both locales translate the unavailable message", () => {
    for (const locale of ["en_US", "pt_BR"]) {
        const strings = JSON.parse(read("translations/" + locale + ".json"));
        assert.ok(strings[reasonKey]);
        assert.doesNotMatch(strings[reasonKey], /pctrade/);
    }
});
