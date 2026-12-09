// Regression guards for the resources bar pill contrast bug fixed on 2026-12-08:
// - The M3 resources pill paints `tertiaryContainer` (BarContent.getMaterialPillRole)
//   while Resource.qml hard-coded `colOnSecondaryContainer` as its foreground,
//   which rendered 1.32:1 in a light palette / OLED and 1.88:1 without OLED.
// - The classic bar group paints `bar.groupColor` (default layer1, user-selectable)
//   but the resources foreground never followed that role either.
// The foreground must be derived from the role the group actually paints, and the
// role -> on-role mapping must stay complete for every option the UI offers.
// Run with:
//   node --test shell/tests/bar_contrast/bar-contrast.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

function read(relative) {
    return fs.readFileSync(path.join(__dirname, "../../..", relative), "utf8");
}

const appearance = read("shell/modules/common/Appearance.qml");
const barContent = read("shell/modules/ii/bar/BarContent.qml");
const barGroup = read("shell/modules/ii/bar/BarGroup.qml");
const resources = read("shell/modules/ii/bar/Resources.qml");
const resource = read("shell/modules/ii/bar/Resource.qml");
const stylePopup = read("shell/modules/ii/bar/BarGroupStylePopup.qml");
const barConfig = read("shell/modules/ii/settings/pages/BarConfig.qml");
const colorUtils = read("shell/modules/common/functions/ColorUtils.qml");

const declaredColors = new Set(
    [...appearance.matchAll(/property color col([A-Za-z0-9]+)\s*:/g)].map(match => match[1])
);

function onRoleFor(name) {
    const special = { surfaceContainer: "onSurface", onError: "error", onLayer0: "layer0" };
    return special[name] ?? `on${name.charAt(0).toUpperCase()}${name.slice(1)}`;
}

test("the resources pill foreground follows the painted container role", () => {
    const resourceRole = barContent.match(/case "resources":\s*\n\s*return "([A-Za-z0-9]+)";/);
    assert.ok(resourceRole, "BarContent must map the resources pill to a palette role");
    assert.equal(resourceRole[1], "tertiaryContainer");

    assert.match(barContent, /function getMaterialPillColor\(name\)[\s\S]*getMaterialPillRole\(name\)/,
        "getMaterialPillColor must derive from getMaterialPillRole so color and role cannot drift");
    assert.equal((barContent.match(/bgRole: root\.getMaterialPillRole\(modelData\)/g) ?? []).length, 3,
        "every material BarGroup delegate must pass the resolved role");

    assert.match(barGroup, /property string bgRole: "primaryContainer"/,
        "BarGroup must know the role behind its bgColor");
    assert.match(barGroup, /readonly property var backgroundSpec:/,
        "BarGroup must expose the role and color it actually paints from one source");
    assert.match(barGroup, /readonly property string backgroundColorRole: root\.backgroundSpec\.role/);
    assert.match(barGroup, /readonly property color backgroundColor: root\.backgroundSpec\.color/);
    assert.match(barGroup, /when: root\.paintsContainer \|\| root\.hasContentOverride/,
        "painted containers must push groupContentColor to their widget");
});

test("group widgets get a role-derived, contrast-checked foreground", () => {
    assert.match(barGroup, /readonly property color backgroundColorSolid:[\s\S]*compositeOver/,
        "the measured background must be composited (OLED containers carry alpha)");
    assert.match(barGroup, /if \(ColorUtils\.contrastRatio\(preferred, root\.backgroundColorSolid\) >= 4\.5\) return preferred;/,
        "the on-role is kept only when it reaches 4.5:1 on the painted container");
    assert.match(barGroup, /ColorUtils\.contrastRatio\(Appearance\.colors\.colOnLayer0, root\.backgroundColorSolid\)/,
        "otherwise a readable scheme extreme is used");

    assert.match(resources, /property color groupContentColor: Appearance\.colors\.colOnLayer1/);
    assert.match(resources, /property color contentColor: groupContentColor/);
    assert.doesNotMatch(resources, /colOnSecondaryContainer/,
        "Resources must not hard-code a foreground role");

    assert.match(resource, /property color contentColor: Appearance\.colors\.colOnLayer1/);
    assert.doesNotMatch(resource, /colOnSecondaryContainer/,
        "Resource must not hard-code a foreground role");
    assert.match(resource, /StyledText\s*\{\s*\n\s*id: percentageText[\s\S]*?color: root\.contentColor/,
        "the numeric value must use the same container foreground");
});

test("every selectable group color has an on-role in the palette", () => {
    const declared = barConfig.match(/text: Translation\.tr\("Group Color"\)[\s\S]{0,200}?options: \[([^\]]+)\]/);
    assert.ok(declared, "Group Color options must be discoverable");
    const groupColorOptions = [...declared[1].matchAll(/"([A-Za-z0-9]+)"/g)].map(match => match[1]);

    const popupOptions = stylePopup.match(/colorOptions: \[([^\]]+)\]/);
    assert.ok(popupOptions, "per-widget background options must be discoverable");
    const styleOptions = [...popupOptions[1].matchAll(/"([A-Za-z0-9]+)"/g)].map(match => match[1]);

    const materialRoles = ["primaryContainer", "secondaryContainer", "tertiaryContainer", "primary"];
    for (const option of new Set([...groupColorOptions, ...styleOptions, ...materialRoles])) {
        if (option === "transparent" || option === "black") continue;
        const role = onRoleFor(option);
        const declaredRole = role.charAt(0).toUpperCase() + role.slice(1);
        assert.ok(declaredColors.has(declaredRole), `Appearance.colors.col${declaredRole} is missing for option "${option}"`);
    }
});

test("ColorUtils exposes WCAG contrast on composited colors", () => {
    assert.match(colorUtils, /function compositeOver\(color, background\)/);
    assert.match(colorUtils, /function relativeLuminance\(color\)/);
    assert.match(colorUtils, /0\.2126 \* channel\(c\.r\) \+ 0\.7152 \* channel\(c\.g\) \+ 0\.0722 \* channel\(c\.b\)/);
    assert.match(colorUtils, /function contrastRatio\(foreground, background\)/);
    assert.match(colorUtils, /const l1 = relativeLuminance\(compositeOver\(foreground, background\)\);/,
        "translucent foregrounds must be composited before measuring");
});
