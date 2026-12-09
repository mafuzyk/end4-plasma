// Regression guards for the settings page regressions fixed on 2026-12-08:
// - PlasmaConfig called a non-existent PlasmaCatalog.idleCards().
// - Pages were instantiated under an invisible Loader, which left off-screen
//   GroupedList rows without scene-graph nodes (blank sections after scrolling).
// Run with:
//   node --test shell/tests/settings_pages/settings-pages.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

function read(relative) {
    return fs.readFileSync(path.join(__dirname, "../../..", relative), "utf8");
}

const catalogSource = fs.readFileSync(
    path.join(__dirname, "../../modules/ii/settings/plasmaSettings.js"),
    "utf8"
).replace(/^\s*\.pragma[^\n]*\n/gm, "");

const moduleShim = { exports: {} };
new Function("module", catalogSource + "\nmodule.exports = { cards, kcmIds, powerCards, powerKcmIds, windowCards };")(moduleShim);

test("every PlasmaCatalog function used by PlasmaConfig exists", () => {
    const qml = read("shell/modules/ii/settings/pages/PlasmaConfig.qml");
    const used = new Set([...qml.matchAll(/PlasmaCatalog\.([A-Za-z_]\w*)\s*\(/g)].map(match => match[1]));
    assert.ok(used.size >= 3, "expected cards, powerCards and windowCards");
    for (const name of used) {
        assert.equal(typeof moduleShim.exports[name], "function", `PlasmaCatalog.${name}() is missing`);
    }
});

test("PlasmaConfig renders all three catalog sections", () => {
    const qml = read("shell/modules/ii/settings/pages/PlasmaConfig.qml");
    for (const section of ["Workspaces & input", "Idle & power", "Windows & display"]) {
        assert.match(qml, new RegExp(`Translation\\.tr\\("${section}"\\)`), `${section} section is present`);
    }
    assert.doesNotMatch(qml, /implicitHeight:\s*item\s*\?/, "Loader.implicitHeight is read-only");
});

test("settings pages stay visible and hide via opacity", () => {
    const qml = read("shell/modules/ii/settings/SettingsContent.qml");
    assert.doesNotMatch(qml, /visible:\s*isActive/, "hiding the Loader makes off-screen GroupedList rows blank");
    assert.match(qml, /visible:\s*true/);
    assert.match(qml, /enabled:\s*isActive/);
});
