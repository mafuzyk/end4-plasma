// Guards the sidebar reload action: KWin must only restart QuickShell, while
// Hyprland and Niri keep reloading their compositor config.
// Run with:
//   node --test shell/tests/sidebar_reload/sidebar-reload.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "../../..");

function read(relative) {
    return fs.readFileSync(path.join(root, relative), "utf8");
}

function translations(locale) {
    return JSON.parse(read(`shell/translations/${locale}.json`));
}

const sidebar = read("shell/modules/ii/sidebarRight/SidebarRightContent.qml");

function reloadShellBody() {
    const match = sidebar.match(/function reloadShell\(\) \{([\s\S]*?)\n    \}/);
    assert.ok(match, "reloadShell() is defined");
    return match[1];
}

test("the reload action never calls hyprctl on KWin", () => {
    const body = reloadShellBody();
    assert.match(body, /WM\.compositor !== "kwin"/, "hyprctl is gated off KWin");
    assert.match(body, /\[\s*"hyprctl",\s*"reload"\s*\]/, "Hyprland still reloads its config");
    assert.match(body, /WM\.compositor === "niri"/, "Niri branch is preserved");
    assert.match(body, /\[\s*"niri",\s*"msg",\s*"action",\s*"reload-config"\s*\]/, "Niri still reloads its config");
    assert.match(body, /Quickshell\.reload\(true\)/, "QuickShell is always restarted");
});

test("both sidebar reload buttons share the compositor-aware action and label", () => {
    const buttons = sidebar.match(/buttonIcon: "restart_alt"[\s\S]*?StyledToolTip \{[\s\S]*?\n\s*\}/g) ?? [];
    assert.equal(buttons.length, 2, "both restart buttons are present");
    for (const button of buttons) {
        assert.match(button, /onClicked: root\.reloadShell\(\)/);
        assert.match(button, /text: root\.reloadShellLabel/);
    }
    assert.match(sidebar, /WM\.compositor === "kwin"[\s\S]*Translation\.tr\("Reload Quickshell"\)/);
});

test("the KWin tooltip and welcome instruction are translated in pt_BR", () => {
    const pt = translations("pt_BR");
    const en = translations("en_US");
    assert.equal(en["Reload Quickshell"], "Reload Quickshell");
    assert.equal(pt["Reload Quickshell"], "Recarregar Quickshell");
    assert.equal(pt["Reload Niri & Quickshell"], "Recarregar Niri & Quickshell");

    const kwinWelcome = 'Change any time later with /dark, /light, /wallpaper in the launcher\nIf the shell\'s colors aren\'t changing:\n    1. Open the right sidebar with Super+N\n    2. Click "Reload Quickshell" in the top-right corner';
    assert.equal(
        pt[kwinWelcome],
        'Mude depois com /dark, /light, /wallpaper no launcher\nSe as cores não mudarem:\n    1. Abra a barra direita com Super+N\n    2. Clique em "Recarregar Quickshell" no canto superior direito'
    );
    assert.match(read("shell/welcome.qml"), /WM\.compositor === "kwin"[\s\S]*Reload Quickshell/);
});
