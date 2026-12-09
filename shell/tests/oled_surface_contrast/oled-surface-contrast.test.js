// Regression guards for the OLED light-palette contrast bug fixed on 2026-12-08:
// - Uptime, quick-toggle labels/icons and ResourcesPopup cards rendered dark
//   light-scheme foregrounds on translucent layers that composite to near-black
//   in OLED (measured 1.04:1 text, 1.13:1 icons).
// - OLED repainted only a few backgrounds; the layers themselves are translucent
//   solved overlays, so the foreground must be chosen from the pixels they
//   actually composite to, not from the palette's on-role.
// A global on-role repaint was rejected because many app surfaces still paint
// raw M3 light colors (Settings, overview dialogs, AI sidebar) and would become
// light-on-light. The shared resolver is applied where the painted surface is
// known, so unmodified surfaces stay unmodified.
// Run with:
//   node --test shell/tests/oled_surface_contrast/oled-surface-contrast.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

function read(relative) {
    return fs.readFileSync(path.join(__dirname, "../../..", relative), "utf8");
}

const appearance = read("shell/modules/common/Appearance.qml");
const sidebar = read("shell/modules/ii/sidebarRight/SidebarRightContent.qml");
const quickToggle = read("shell/modules/ii/sidebarRight/quickToggles/classicStyle/QuickToggleButton.qml");
const androidToggle = read("shell/modules/ii/sidebarRight/quickToggles/androidStyle/AndroidQuickToggleButton.qml");
const sliders = read("shell/modules/ii/sidebarRight/QuickSliders.qml");
const statusButton = read("shell/modules/ii/sidebarRight/notifications/NotificationStatusButton.qml");
const notificationList = read("shell/modules/ii/sidebarRight/notifications/NotificationList.qml");
const pagePlaceholder = read("shell/modules/common/widgets/PagePlaceholder.qml");
const resourceCard = read("shell/modules/common/widgets/ResourceCard.qml");
const resourcesPopup = read("shell/modules/ii/bar/ResourcesPopup.qml");

// --- WCAG math (mirrors ColorUtils.qml) -------------------------------------
function channel(x) {
    return x <= 0.04045 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4);
}

function luminance([r, g, b]) {
    return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b);
}

function over([r, g, b, a], [br, bg, bb]) {
    return [r * a + br * (1 - a), g * a + bg * (1 - a), b * a + bb * (1 - a)];
}

function contrast(fg, bg) {
    const l1 = luminance(over(fg.length === 4 ? fg : [...fg, 1], bg));
    const l2 = luminance(bg);
    return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05);
}

function hex(value) {
    return [1, 3, 5].map(i => parseInt(value.slice(i, i + 2), 16) / 255);
}

function mix(color, other, percentage) {
    return color.map((c, i) => percentage * c + (1 - percentage) * other[i]);
}

function solveOverlay(base, target, opacity) {
    return [...target.map((t, i) => (t - base[i] * (1 - opacity)) / opacity), opacity];
}

function readableOn(surface, preferred, threshold = 4.5) {
    const solid = over([...surface, 1], [0, 0, 0]);
    if (contrast(preferred, solid) >= threshold) return preferred;
    return [[light.onBackground, 4], [light.inverseOnSurface, 4], [[0, 0, 0], 4], [[1, 1, 1], 4]]
        .map(([c]) => c)
        .find(candidate => contrast(candidate, solid) >= threshold);
}

// Reported profile: the live generated palette was light (background #fff8f7,
// on-background #251818) and uiBackground was OLED with automatic transparency
// (contentTransparency = 0.9).
const light = {
    background: hex("#fff8f7"),
    surfaceContainerLow: hex("#fff0ef"),
    primary: hex("#830918"),
    onBackground: hex("#251818"),
    onSurface: hex("#251818"),
    onSurfaceVariant: hex("#594140"),
    inverseOnSurface: hex("#ffedeb"),
    onPrimary: hex("#ffffff"),
    primaryFixedDim: hex("#ffb3af"),
    tertiary: hex("#603600"),
    tertiaryFixed: hex("#ffdcbe"),
    error: hex("#ba1a1a"),
    errorContainer: hex("#ffdad6"),
};

test("the resolver measures the composited surface and stays local", () => {
    assert.match(appearance, /function compositeUiSurface\(color, base\)/,
        "chrome layers must composite over the effective UI background");
    assert.match(appearance, /function compositePopupSurface\(color\)/,
        "popup children must composite over the popup background");
    assert.match(appearance, /function readableOn\(surface, preferred, threshold = 4\.5\)/);
    assert.match(appearance, /function readableAccentOn\(surface, preferred, candidates, threshold = 3\)/);
    assert.match(appearance, /const candidates = \[m3colors\.m3onBackground, m3colors\.m3inverseOnSurface, "#000000", "#ffffff"\]/,
        "the fallback must cover light and dark real surfaces");
    assert.doesNotMatch(appearance, /property color colOnLayer1: Config\?\.options|property color colOnLayer1: isOled\(\)/,
        "global on-role repaints would break raw M3 light surfaces in Settings/overview");
    assert.match(appearance, /property color colLayer1: ColorUtils\.solveOverlayColor/,
        "the painted layer roles must keep their original translucent definition");
});

test("sidebar chrome chooses foregrounds from the layer it paints on", () => {
    assert.match(sidebar, /readonly property color contentColor: Appearance\.colors\.readableOn\(\s*Appearance\.colors\.compositeUiSurface\(Appearance\.colors\.colLayer1\),\s*Appearance\.colors\.colOnLayer0\)/);
    assert.equal((sidebar.match(/color: contentColor/g) ?? []).length, 2,
        "uptime text and the distro icon must share the resolved color");

    assert.match(quickToggle, /readonly property color contentColor: Appearance\.colors\.readableOn\(/);
    assert.match(quickToggle, /color: toggled \? Appearance\.m3colors\.m3onPrimary : contentColor/);

    assert.match(androidToggle, /readonly property color contentColor: Appearance\.colors\.readableOn\(/);
    assert.match(androidToggle, /readonly property color iconContentColor: Appearance\.colors\.readableOn\(/);
    assert.match(androidToggle, /ColorUtils\.transparentize\(contentColor, enabled \? 0 : 0\.35\)/);
    assert.match(androidToggle, /property color colIcon: expandedSize \? \(\(root\.toggled\) \? Appearance\.colors\.colOnPrimary : iconContentColor\) : colText/);

    assert.match(sliders, /readonly property color baseIconColor: Appearance\.colors\.readableOn\(/);
    assert.equal((sliders.match(/quickSlider\.baseIconColor/g) ?? []).length, 2,
        "both slider icons must follow the resolved foreground");
    assert.match(statusButton, /property color colText: toggled \? Appearance\.m3colors\.m3onPrimary : Appearance\.colors\.readableOn\(/);
});

test("placeholder text follows its container without changing other pages", () => {
    assert.match(pagePlaceholder, /property color contentColor: Appearance\.m3colors\.m3outline/,
        "the default must preserve every other PagePlaceholder caller");
    assert.equal((pagePlaceholder.match(/color: root\.contentColor/g) ?? []).length, 2);
    assert.match(notificationList, /contentColor: Appearance\.colors\.readableOn\(\s*Appearance\.colors\.compositeUiSurface\(Appearance\.colors\.colLayer1\),\s*Appearance\.m3colors\.m3outline\)/);
});

test("resource cards resolve text, accents and status against the painted card", () => {
    assert.match(resourceCard, /readonly property color surfaceColor: Appearance\.colors\.compositePopupSurface\(color\)/);
    assert.match(resourceCard, /readonly property color contentColor: Appearance\.colors\.readableOn\(surfaceColor, Appearance\.colors\.colOnSurface\)/);
    assert.match(resourceCard, /readonly property color sublabelContentColor: root\.sublabelCandidates\.length > 0/);
    assert.match(resourceCard, /readableAccent\(root\.sublabelColor, root\.sublabelCandidates, 4\.5\)/);
    assert.equal((resourceCard.match(/color: root\.contentColor/g) ?? []).length, 2,
        "value and label must both use the resolved content color");
    assert.match(resourceCard, /color: root\.sublabelContentColor/);
    assert.match(resourceCard, /readonly property color errorAccentColor: readableAccent\(/);
    assert.match(resourceCard, /if \(v > 0\.9\) return root\.errorAccentColor/);
    assert.doesNotMatch(resourceCard, /return Appearance\.colors\.colPrimary\b/,
        "the icon accent must go through the readable resolver");
    assert.match(resourcesPopup, /sublabelCandidates: ResourceUsage\.cpuTemp > 80/);
    assert.match(resourcesPopup, /Appearance\.m3colors\.m3tertiaryFixed/,
        "the warm temperature keeps its tertiary hue once it is readable");
});

test("the reported light-palette OLED pairs reach their targets", () => {
    // Chrome layer: solved translucent overlay composited over the OLED base.
    const layer1 = solveOverlay(light.background, light.surfaceContainerLow, 0.1);
    const uiBlack = [0, 0, 0];
    const sidebarSurface = over(layer1, uiBlack);
    const uptime = readableOn(sidebarSurface, light.onBackground);
    assert.ok(contrast(uptime, sidebarSurface) >= 4.5,
        `uptime ${contrast(uptime, sidebarSurface).toFixed(2)}:1`);

    const disabledAlpha = [...uptime, 0.65];
    assert.ok(contrast(disabledAlpha, sidebarSurface) >= 4.5,
        `inactive toggle ${contrast(disabledAlpha, sidebarSurface).toFixed(2)}:1`);

    // Popup card: solved overlay composited over the opaque black popup.
    const cardOverlay = solveOverlay(light.background, light.surfaceContainerLow, 0.1);
    const cardSurface = over(cardOverlay, uiBlack);
    const cardText = readableOn(cardSurface, light.onSurface);
    const cardVariant = readableOn(cardSurface, light.onSurfaceVariant);
    assert.ok(contrast(cardText, cardSurface) >= 4.5,
        `card text ${contrast(cardText, cardSurface).toFixed(2)}:1`);
    assert.ok(contrast(cardVariant, cardSurface) >= 4.5,
        `card sublabel ${contrast(cardVariant, cardSurface).toFixed(2)}:1`);

    assert.ok(contrast(light.primaryFixedDim, cardSurface) >= 3,
        `primary icon ${contrast(light.primaryFixedDim, cardSurface).toFixed(2)}:1`);
    assert.ok(contrast(light.tertiaryFixed, cardSurface) >= 3,
        `tertiary icon ${contrast(light.tertiaryFixed, cardSurface).toFixed(2)}:1`);
    assert.ok(contrast(light.errorContainer, cardSurface) >= 3,
        `error icon ${contrast(light.errorContainer, cardSurface).toFixed(2)}:1`);
});
