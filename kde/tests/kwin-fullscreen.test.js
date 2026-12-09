// Focused tests for the KWin fullscreen predicate used by ScreenCorners.
// Run with: node --test kde/tests/kwin-fullscreen.test.js
const test = require("node:test");
const assert = require("node:assert/strict");

const { fullscreenOnMonitor, barWindow } = require("../overlay/services/kwinFullscreen.js");

const workspaces = [
    { id: 1, output: "DP-1", is_active: true },
    { id: 2, output: "DP-1", is_active: false },
    { id: 1, output: "HDMI-1", is_active: true },
    { id: 2, output: "HDMI-1", is_active: false }
];

function window(overrides) {
    return Object.assign({
        fullscreen: true,
        output: "DP-1",
        workspaceId: 1,
        sticky: false
    }, overrides);
}

test("fullscreen on the same output and desktop hides the corners", () => {
    assert.equal(fullscreenOnMonitor([window()], workspaces, "DP-1"), true);
});

test("fullscreen on a different output does not hide this output's corners", () => {
    assert.equal(fullscreenOnMonitor([window({ output: "HDMI-1" })], workspaces, "DP-1"), false);
    assert.equal(fullscreenOnMonitor([window({ output: "HDMI-1" })], workspaces, "HDMI-1"), true);
});

test("fullscreen on an inactive desktop does not hide the corners", () => {
    assert.equal(fullscreenOnMonitor([window({ workspaceId: 2 })], workspaces, "DP-1"), false);
});

test("fullscreen on a different output and desktop does not hide the corners", () => {
    assert.equal(fullscreenOnMonitor([window({ output: "HDMI-1", workspaceId: 2 })], workspaces, "DP-1"), false);
});

test("sticky fullscreen is independent of the active desktop", () => {
    assert.equal(fullscreenOnMonitor([window({ workspaceId: 2, sticky: true })], workspaces, "DP-1"), true);
});

test("sticky fullscreen still belongs to its output", () => {
    assert.equal(fullscreenOnMonitor([window({ output: "HDMI-1", sticky: true })], workspaces, "DP-1"), false);
});

test("non-fullscreen windows never hide the corners", () => {
    assert.equal(fullscreenOnMonitor([window({ fullscreen: false })], workspaces, "DP-1"), false);
});

test("minimizing the last visible fullscreen restores corners, including for sticky windows", () => {
    const sticky = window({ workspaceId: 2, sticky: true, minimized: true });
    const regular = window({ minimized: true });
    assert.equal(fullscreenOnMonitor([sticky, regular], workspaces, "DP-1"), false);
    regular.minimized = false;
    assert.equal(fullscreenOnMonitor([sticky, regular], workspaces, "DP-1"), true);
});

test("each bar selects its local active client, or the largest visible local fallback", () => {
    const dp = workspaces[0], hdmi = workspaces[2];
    const focused = window({ id: "a", width: 20, height: 20, title: "Kate", class: "kate" });
    const larger = window({ id: "b", width: 90, height: 90 });
    const other = window({ id: "c", output: "HDMI-1", width: 100, height: 100 });
    const clients = [larger, other, focused];
    assert.equal(barWindow(clients, dp, "a"), focused);
    assert.equal(barWindow(clients, hdmi, "a"), other);
    assert.equal(barWindow(clients, dp, "c"), larger);
    assert.equal(barWindow(clients, dp, ""), larger);
});

test("minimized and off-desktop clients are not candidates, even when marked active", () => {
    const sticky = window({ id: "s", workspaceId: 2, sticky: true, width: 1, height: 1 });
    const minimized = window({ id: "m", minimized: true, width: 100, height: 100 });
    const offDesktop = window({ id: "x", workspaceId: 2, width: 99, height: 99 });
    const clients = [minimized, offDesktop, sticky];
    assert.equal(barWindow(clients, workspaces[0], "m"), sticky);
    assert.equal(barWindow(clients, workspaces[0], "x"), sticky);
    assert.equal(barWindow(clients, workspaces[2], "s"), null);
    assert.equal(barWindow([minimized, offDesktop], workspaces[0], "x"), null);
    assert.equal(barWindow(clients, null, "m"), null);
});

test("missing monitor name, active workspace or state is safe", () => {
    assert.equal(fullscreenOnMonitor([window()], workspaces, ""), false);
    assert.equal(fullscreenOnMonitor([window()], workspaces, undefined), false);
    assert.equal(fullscreenOnMonitor([window()], [], "DP-1"), false);
    assert.equal(fullscreenOnMonitor(null, null, "DP-1"), false);
});

test("a window without a resolved output does not match a real monitor", () => {
    assert.equal(fullscreenOnMonitor([window({ output: "" })], workspaces, "DP-1"), false);
});
