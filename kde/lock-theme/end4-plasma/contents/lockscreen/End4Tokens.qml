/*
    SPDX-FileCopyrightText: end4 contributors

    SPDX-License-Identifier: GPL-3.0-or-later

    end4 lockscreen design tokens (greeter-native, no shell imports).

    Static dark/light values are the frozen greeter palettes from the
    design spec section 3.1. A fresh snapshot palette (End4Palette)
    overrides them role by role. Kirigami.Theme luminance selects the
    static scheme when no snapshot palette is present.
*/

pragma Singleton

import QtQuick
import org.kde.kirigami as Kirigami

QtObject {
    // Wallpaper treatment (spec section 3.3): pre-blurred asset when
    // the snapshot provides one; otherwise the stock WallpaperFader
    // (kept in LockScreenUi) plus these scrims, raised on failure.
    readonly property string wallpaperTreatment: "pre-blurred-or-fader"
    readonly property color scrimColor: Qt.rgba(0, 0, 0, 0.45)
    readonly property real scrimOpacity: End4Palette.blurredFailed ? 0.35 : 0.12
    readonly property color clockShadowColor: Qt.rgba(0, 0, 0, 0.7)

    readonly property var snapshotPalette: End4Palette.palette

    // Static scheme selection: snapshot mode wins, then Kirigami
    // background luminance.
    readonly property bool darkMode: {
        if (snapshotPalette && snapshotPalette.variant)
            return snapshotPalette.variant !== "light";
        var bg = Kirigami.Theme.backgroundColor;
        return (0.299 * bg.r + 0.587 * bg.g + 0.114 * bg.b) < 0.5;
    }

    // Role lookup: snapshot value, else static dark/light value.
    function role(name, darkValue, lightValue) {
        if (snapshotPalette && snapshotPalette[name] !== undefined)
            return snapshotPalette[name];
        return darkMode ? darkValue : lightValue;
    }

    readonly property color primary: role("primary", "#f2b8c6", "#00696d")
    readonly property color onPrimary: role("onPrimary", "#5b2233", "#ffffff")
    readonly property color primaryContainer: role("primaryContainer", "#733334", "#cfe8e4")
    readonly property color onPrimaryContainer: role("onPrimaryContainer", "#ffd9e2", "#00201d")
    readonly property color surface: role("surface", "#733334", "#edf4f0")
    readonly property real surfaceAlpha: snapshotPalette && snapshotPalette.surfaceAlpha !== undefined
        ? snapshotPalette.surfaceAlpha : (darkMode ? 0.90 : 0.94)
    readonly property color card: role("card", "#602a2c", "#edf4f0")
    readonly property real cardAlpha: snapshotPalette && snapshotPalette.cardAlpha !== undefined
        ? snapshotPalette.cardAlpha : (darkMode ? 0.93 : 0.96)
    readonly property color field: role("field", "#3c181b", "#ffffff")
    readonly property color onSurface: role("onSurface", "#f6e3e3", "#14201c")
    readonly property color onSurfaceVariant: role("onSurfaceVariant", "#e3c4bd", "#42564f")
    readonly property color outline: role("outline", "#a67c78", "#7d8b85")
    readonly property color borderOnGlass: role("borderOnGlass", "#f6e3e3", "#14201c")
    readonly property real borderOnGlassAlpha: snapshotPalette && snapshotPalette.borderOnGlass !== undefined
        ? 1.0 : (darkMode ? 0.26 : 0.22)
    readonly property color error: role("error", "#ffb59d", "#ba1a1a")
    readonly property color onError: role("onError", "#690005", "#ffffff")
    readonly property color errorContainer: role("errorContainer", "#93000a", "#ffdad6")
    readonly property color onErrorContainer: role("onErrorContainer", "#ffdad6", "#93000a")
    readonly property color scrimTop: role("scrimTop", "#14080a", "#1c2c28")
    readonly property color scrimBottom: role("scrimBottom", "#14080a", "#1c2c28")
    readonly property real scrimTopAlpha: darkMode ? (End4Palette.blurredFailed ? 0.52 : 0.34)
                                                  : (End4Palette.blurredFailed ? 0.18 : 0.08)
    readonly property real scrimBottomAlpha: darkMode ? (End4Palette.blurredFailed ? 0.62 : 0.44)
                                                     : (End4Palette.blurredFailed ? 0.30 : 0.16)
    readonly property color focusRing: role("focusRing", "#f2b8c6", "#00696d")
    readonly property color focusRingGap: role("focusRingGap", "#2a1517", "#e6efea")

    // Keep preset hues when they work. Check both extreme wallpaper
    // backdrops so a translucent card never depends on a lucky crop.
    function luminance(r, g, b) {
        function linear(c) { return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4); }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b);
    }
    function readable(ink: color, bg: color, alpha: real): color {
        const low = luminance(bg.r*alpha, bg.g*alpha, bg.b*alpha);
        const gap = 1-alpha;
        const high = luminance(bg.r*alpha+gap, bg.g*alpha+gap, bg.b*alpha+gap);
        const fg = luminance(ink.r, ink.g, ink.b);
        if (fg <= low && (low+.05)/(fg+.05) >= 4.5
                || fg >= high && (fg+.05)/(high+.05) >= 4.5)
            return ink;
        return (low+.05)/.05 >= 1.05/(high+.05) ? "#000000" : "#ffffff";
    }
    readonly property color islandInk: readable(onSurface, surface, surfaceAlpha)
    readonly property color islandSecondaryInk: readable(onSurfaceVariant, surface, surfaceAlpha)
    readonly property color cardInk: readable(onSurface, card, cardAlpha)
    readonly property color cardSecondaryInk: readable(onSurfaceVariant, card, cardAlpha)

    // The media art and side controls share one size inside the island's padding.
    readonly property int controlSize: Math.round(Kirigami.Units.gridUnit * 1.9)

    // Layout constants (spec section 4, Kirigami units).
    readonly property int islandRadius: Kirigami.Units.gridUnit * 2 - 2 // ~34px at 1x
    readonly property int auxRadius: Kirigami.Units.gridUnit * 2 - 6 // ~30px at 1x
    readonly property int islandPadding: Kirigami.Units.smallSpacing * 2 // ~8px at 1x

    // Explicit breakpoints (addendum resolution matrix; logical px).
    // narrow: aux hides first, then media text elides / layout code
    // drops, identity layout chip drops, VK chip becomes icon-only.
    readonly property int narrowWidth: 1400
    readonly property int veryNarrowWidth: 1000
    readonly property int shortHeight: 800
}
