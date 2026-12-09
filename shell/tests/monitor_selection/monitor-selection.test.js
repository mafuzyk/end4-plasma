// Focused tests for the monitor selection helpers shared by BarConfig and
// BackgroundConfig. Run with:
//   node --test shell/tests/monitor_selection/monitor-selection.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const source = fs.readFileSync(
    path.join(__dirname, "../../modules/common/functions/monitorSelection.js"),
    "utf8"
).replace(/^\s*\.pragma[^\n]*\n/gm, "");

const moduleShim = { exports: {} };
new Function("module", source + "\nmodule.exports = { namesFor, visible, isSelected, toggle };")(moduleShim);
const { namesFor, visible, isSelected, toggle } = moduleShim.exports;

test("connected and saved names are merged without duplicates", () => {
    assert.deepEqual(
        namesFor(["Virtual-0", "Virtual-1"], ["Virtual-1", "HDMI-9"]),
        ["Virtual-0", "Virtual-1", "HDMI-9"]
    );
    assert.deepEqual(namesFor(["Virtual-0"], []), ["Virtual-0"]);
    assert.deepEqual(namesFor([], ["HDMI-9"]), ["HDMI-9"]);
});

test("the selector is visible for several connected screens or a saved selection", () => {
    assert.equal(visible(["Virtual-0", "Virtual-1"], []), true);
    assert.equal(visible(["Virtual-0"], []), false);
    assert.equal(visible(["Virtual-0"], ["HDMI-9"]), true);
    assert.equal(visible(["Virtual-0"], ["Virtual-0"]), true);
});

test("an empty list selects every screen and an explicit list selects names", () => {
    assert.equal(isSelected([], "Virtual-0"), true);
    assert.equal(isSelected(["Virtual-0"], "Virtual-0"), true);
    assert.equal(isSelected(["Virtual-0"], "Virtual-1"), false);
    assert.equal(isSelected(["HDMI-9"], "Virtual-0"), false);
});

test("turning a screen off from All starts from the connected set", () => {
    assert.deepEqual(toggle(["Virtual-0", "Virtual-1"], [], "Virtual-1"), ["Virtual-0"]);
});

test("saved names of disconnected screens survive another toggle", () => {
    assert.deepEqual(
        toggle(["Virtual-0", "Virtual-1"], ["Virtual-0", "HDMI-9"], "Virtual-0"),
        ["HDMI-9"]
    );
    assert.deepEqual(
        toggle(["Virtual-0", "Virtual-1"], ["HDMI-9"], "Virtual-1"),
        ["HDMI-9", "Virtual-1"]
    );
});

test("an explicit multi-screen selection stays explicit", () => {
    let saved = toggle(["Virtual-0", "Virtual-1"], [], "Virtual-1");
    assert.deepEqual(saved, ["Virtual-0"]);

    saved = toggle(["Virtual-0", "Virtual-1"], saved, "Virtual-1");
    assert.deepEqual(saved, ["Virtual-0", "Virtual-1"]);

    // Selecting every connected screen explicitly still differs from All.
    saved = toggle(["Virtual-0", "Virtual-1"], saved, "Virtual-0");
    assert.deepEqual(saved, ["Virtual-1"]);
});

test("removing the last selected screen falls back to All (legacy)", () => {
    assert.deepEqual(toggle(["Virtual-0", "Virtual-1"], ["HDMI-9"], "HDMI-9"), []);
    assert.deepEqual(toggle(["Virtual-0"], ["Virtual-0"], "Virtual-0"), []);
});

test("missing or invalid state is safe", () => {
    assert.deepEqual(namesFor(null, null), []);
    assert.equal(visible(null, null), false);
    assert.equal(isSelected(null, "Virtual-0"), true);
    assert.deepEqual(toggle(null, ["HDMI-9"], "Virtual-0"), ["HDMI-9", "Virtual-0"]);
    assert.deepEqual(toggle(["Virtual-0"], ["Virtual-0"], ""), ["Virtual-0"]);
});
