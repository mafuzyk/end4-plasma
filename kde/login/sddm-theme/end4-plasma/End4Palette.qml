import QtQuick

// Static Material You palette for the greeter. Values are the frozen,
// opaque equivalents from presets/{dark,light}/palette.json (sampled
// from the preset wallpapers); the pre-login greeter is outside the
// user session and does not read the live matugen palette. A future
// preset sync that changes colors must update these values together
// with palette.json and theme.conf (see README.md).
QtObject {
    id: root

    // Set from theme.conf ColorScheme ("light" enables the light roles).
    property bool light: false

    // Avoid on<Role> identifiers next to <role> properties: Qt can
    // treat their initializer as a handler and leave the color black.
    readonly property color primary: light ? "#00696d" : "#f2b8c6"
    readonly property color primaryInk: light ? "#ffffff" : "#5b2233"
    readonly property color primaryContainer: light ? "#cfe8e4" : "#733334"
    readonly property color primaryContainerInk: light ? "#00201d" : "#ffd9e2"

    // Card surface (opaque equivalent of the mockup glass over the
    // blurred wallpaper) and text on it.
    readonly property color card: light ? "#edf4f0" : "#602a2c"
    readonly property color field: light ? "#ffffff" : "#3c181b"
    readonly property color onSurface: light ? "#14201c" : "#f6e3e3"
    readonly property color onSurfaceVariant: light ? "#42564f" : "#e3c4bd"
    readonly property color outline: light ? "#7d8b85" : "#a67c78"
    readonly property color borderOnGlass: light ? "#3814201c" : "#42f6e3e3"

    readonly property color error: light ? "#ba1a1a" : "#ffb59d"
    readonly property color errorInk: light ? "#ffffff" : "#690005"
    readonly property color errorContainer: light ? "#ffdad6" : "#93000a"
    readonly property color errorContainerInk: light ? "#93000a" : "#ffdad6"

    readonly property color scrimTop: light ? "#141c2c28" : "#5714080a"
    readonly property color scrimBottom: light ? "#291c2c28" : "#7014080a"
    readonly property color clockOnWallpaper: light ? "#14201c" : "#f6e3e3"
    // Shown only if the wallpaper asset fails to load.
    readonly property color surfaceFallback: card

    // Visible focus: 2 px ring in `primary` on a 2 px `focusRingGap`
    // offset from the control edge (never color-alone).
    readonly property color focusRing: primary
    readonly property color focusRingGap: light ? "#e6efea" : "#2a1517"

    readonly property string fontFamily: "Google Sans Flex,Inter,Noto Sans,sans-serif"
}
