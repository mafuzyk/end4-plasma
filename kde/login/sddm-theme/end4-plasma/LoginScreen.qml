import QtQuick
import QtQuick.Layouts

// Full login screen: blurred wallpaper (baked asset, never live
// blur), clock, centered card, session chip bottom-left, hostname
// bottom-center and power actions bottom-right.
//
// Greeter objects (sddm / userModel / sessionModel / keyboard /
// config) are injected as properties by main.qml, which reads the
// SDDM context properties. That keeps every component loadable by
// the mock harness in kde/tests/ without a greeter.
FocusScope {
    id: root

    signal startLogin(string username, string password, int sessionIndex)

    property var sddmRef
    property var userModelRef
    property var sessionModelRef
    property var keyboardRef
    property var configRef

    // Harness overrides (empty = derive from configRef).
    property string wallpaperOverride: ""
    property bool capsLockOverride: false
    property bool capsLockOverrideActive: false

    // Greeter config keys are capitalized (theme.conf [General]);
    // the mock harness uses lowercase QML properties. Accept both.
    function cfg(name) {
        if (!configRef)
            return undefined;
        const direct = configRef[name];
        if (direct !== undefined)
            return direct;
        return configRef[name.charAt(0).toLowerCase() + name.slice(1)];
    }
    property bool followBundledPreset: false
    readonly property bool useBundledSelection: followBundledPreset && presetSelector.enabledFlag
    BundledPresetSelector { id: presetSelector }
    readonly property bool light: useBundledSelection ? presetSelector.lightSelected
        : String(cfg("ColorScheme")) === "light"

    readonly property string wallpaperName: {
        if (wallpaperOverride.length > 0)
            return wallpaperOverride;
        if (useBundledSelection)
            return light ? "wallpaper-light-blurred.jpg" : "wallpaper-blurred.jpg";
        const configured = cfg("Wallpaper");
        if (configured && String(configured).length > 0)
            return String(configured);
        return light ? "wallpaper-light-blurred.jpg" : "wallpaper-blurred.jpg";
    }
    readonly property string wallpaperSource: {
        const name = wallpaperName;
        if (name.startsWith("file://") || name.startsWith(":"))
            return name;
        if (name.startsWith("/"))
            return "file://" + name;
        return Qt.resolvedUrl(name).toString();
    }
    readonly property real requestedScale: {
        const raw = cfg("Scale");
        const value = parseFloat(raw);
        if (isNaN(value))
            return 1.0;
        return Math.max(0.75, Math.min(2.0, value));
    }
    // Fit guard: never let the requested scale clip the card on
    // short/narrow outputs. At 1920x1080 scale 2.0 still fits.
    // Resolution breakpoints (see README.md matrix): the card is
    // ~380 units tall at scale 1.0; clock zone ~66 and footer zone
    // ~64 at scale 1.0, so 510*scale must fit the output height.
    // Horizontally the centered card (400*scale) must clear the
    // session chip + power chips at both edges: 860*scale must fit
    // the output width. The fit guard clamps the requested scale
    // instead of ever overlapping card/clock/chips.
    readonly property real uiScale: {
        const byHeight = (Math.max(height, 1) - 24) / 510;
        const byWidth = (Math.max(width, 1) - 32) / 860;
        return Math.min(requestedScale, Math.max(0.7, Math.min(byHeight, byWidth)));
    }
    readonly property bool compactHeight: height < 800
    readonly property bool capsLockOn: capsLockOverrideActive ? capsLockOverride
        : (keyboardRef !== null && keyboardRef !== undefined && keyboardRef.capsLock === true)
    readonly property string hostName: {
        if (sddmRef && sddmRef.hostName)
            return String(sddmRef.hostName);
        const configuredHost = cfg("HostName");
        if (configuredHost)
            return String(configuredHost);
        return "";
    }
    readonly property int currentSessionIndex: sessionChip.currentIndex

    property bool authenticating: false
    property bool loginError: false
    property real shakeOffset: 0

    // Convenience surface for harnesses/tests; greeter code paths
    // inside LoginCard remain the source of truth.
    property alias passwordField: card.passwordField
    function currentCardUsername() {
        return card.selectedUsername();
    }
    function setPasswordText(text) {
        card.passwordField.text = text;
    }

    function startLoginInternal(username, password) {
        if (authenticating)
            return;
        loginError = false;
        authenticating = true;
        card.focusPassword();
        root.startLogin(username, password, sessionChip.currentIndex);
        if (sddmRef && typeof sddmRef.login === "function")
            sddmRef.login(username, password, sessionChip.currentIndex);
    }

    // SDDM restores window focus after show; force the password
    // field (or username field in the no-user-list case) shortly
    // after load, same workaround Breeze uses for the first frame.
    Timer {
        interval: 200
        running: true
        repeat: false
        onTriggered: card.focusFirstControl()
    }

    Keys.onEscapePressed: card.clearPassword()

    Connections {
        target: root.sddmRef
        function onLoginFailed() {
            root.authenticating = false;
            root.loginError = true;
            card.clearPassword();
            card.focusPassword();
            rejectShake.start();
        }
        function onLoginSucceeded() {
            root.authenticating = false;
            root.loginError = false;
            fadeOut.start();
        }
    }

    SequentialAnimation {
        id: rejectShake
        NumberAnimation { target: root; property: "shakeOffset"; to: -10 * root.uiScale; duration: 60 }
        NumberAnimation { target: root; property: "shakeOffset"; to: 10 * root.uiScale; duration: 90 }
        NumberAnimation { target: root; property: "shakeOffset"; to: -6 * root.uiScale; duration: 80 }
        NumberAnimation { target: root; property: "shakeOffset"; to: 0; duration: 60 }
    }

    NumberAnimation {
        id: fadeOut
        target: root
        property: "opacity"
        to: 0
        duration: 250
    }

    End4Palette {
        id: greeterColors
        light: root.light
    }

    // --- wallpaper (pre-blurred asset) + scrims ---------------------
    Rectangle {
        anchors.fill: parent
        visible: wallpaperImage.status === Image.Error
        color: greeterColors.surfaceFallback
    }

    Image {
        id: wallpaperImage
        anchors.fill: parent
        source: root.wallpaperSource
        sourceSize.width: 1920
        sourceSize.height: 1080
        fillMode: Image.PreserveAspectCrop
        smooth: true
        asynchronous: true
        Accessible.ignored: true
    }

    Rectangle {
        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: parent.height * 0.32
        gradient: Gradient {
            GradientStop { position: 0.0; color: greeterColors.scrimTop }
            GradientStop { position: 1.0; color: "transparent" }
        }
        Accessible.ignored: true
    }
    Rectangle {
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: parent.height * 0.32
        gradient: Gradient {
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 1.0; color: greeterColors.scrimBottom }
        }
        Accessible.ignored: true
    }

    // --- clock (top-center, text) -----------------------------------
    Text {
        id: clockText
        anchors {
            top: parent.top
            horizontalCenter: parent.horizontalCenter
            // Compact outputs (<800px tall): smaller clock block;
            // never cross into the card.
            topMargin: Math.max(8, Math.min(Math.round((root.compactHeight ? 16 : 36) * root.uiScale),
                                            card.y - height - Math.round(12 * root.uiScale)))
        }
        property var now: new Date()
        text: Qt.formatDateTime(now, "hh:mm")
        color: greeterColors.clockOnWallpaper
        font.family: greeterColors.fontFamily
        font.pixelSize: Math.round((root.compactHeight ? 20 : 26) * root.uiScale)
        font.weight: Font.Medium
        Accessible.name: Qt.formatDateTime(now, qsTr("hh:mm"))
        Accessible.role: Accessible.StaticText

        Timer {
            interval: 1000
            running: true
            repeat: true
            onTriggered: clockText.now = new Date()
        }
    }

    // --- centered card ----------------------------------------------
    LoginCard {
        id: card
        anchors.centerIn: parent
        themeColors: greeterColors
        uiScale: root.uiScale
        userModelRef: root.userModelRef
        authenticating: root.authenticating
        loginError: root.loginError
        capsLockOn: root.capsLockOn
        nextTabItem: sessionChip
        transform: Translate { x: root.shakeOffset }

        onLoginRequested: (username, password) => root.startLoginInternal(username, password)
    }

    // Clicking anywhere outside a control returns focus to the
    // password field (keyboard path stays primary).
    MouseArea {
        anchors.fill: parent
        z: -1
        onClicked: card.focusFirstControl()
    }

    // --- footer -------------------------------------------------------
    RowLayout {
        anchors {
            left: parent.left
            right: parent.right
            bottom: parent.bottom
            margins: Math.round(20 * root.uiScale)
        }
        spacing: Math.round(12 * root.uiScale)

        SessionChip {
            id: sessionChip
            themeColors: greeterColors
            uiScale: root.uiScale
            model: root.sessionModelRef
            currentIndex: {
                if (!root.sessionModelRef)
                    return 0;
                const last = root.sessionModelRef.lastIndex;
                return (last === undefined || last === null || last < 0) ? 0 : last;
            }
            enabled: !root.authenticating && root.sessionModelRef && (root.sessionModelRef.count || 0) > 1
            visible: root.sessionModelRef && (root.sessionModelRef.count || 0) > 0
            KeyNavigation.tab: suspendButton
        }

        Item { Layout.fillWidth: true }

        RowLayout {
            spacing: Math.round(10 * root.uiScale)

            PowerButton {
                id: suspendButton
                themeColors: greeterColors
                uiScale: root.uiScale
                iconSource: Qt.resolvedUrl(greeterColors.light ? "assets/icon-suspend-light.svg" : "assets/icon-suspend-dark.svg").toString()
                Accessible.name: qsTr("Sleep")
                Accessible.role: Accessible.Button
                enabled: !root.authenticating && root.sddmRef && root.sddmRef.canSuspend === true
                visible: root.sddmRef !== null && root.sddmRef !== undefined
                KeyNavigation.tab: rebootButton
                onClicked: root.sddmRef.suspend()
            }

            PowerButton {
                id: rebootButton
                themeColors: greeterColors
                uiScale: root.uiScale
                iconSource: Qt.resolvedUrl(greeterColors.light ? "assets/icon-reboot-light.svg" : "assets/icon-reboot-dark.svg").toString()
                Accessible.name: qsTr("Restart")
                Accessible.role: Accessible.Button
                enabled: !root.authenticating && root.sddmRef && root.sddmRef.canReboot === true
                visible: root.sddmRef !== null && root.sddmRef !== undefined
                KeyNavigation.tab: powerOffButton
                onClicked: root.sddmRef.reboot()
            }

            PowerButton {
                id: powerOffButton
                themeColors: greeterColors
                uiScale: root.uiScale
                iconSource: Qt.resolvedUrl(greeterColors.light ? "assets/icon-power-light.svg" : "assets/icon-power-dark.svg").toString()
                Accessible.name: qsTr("Shut down")
                Accessible.role: Accessible.Button
                enabled: !root.authenticating && root.sddmRef && root.sddmRef.canPowerOff === true
                visible: root.sddmRef !== null && root.sddmRef !== undefined
                onClicked: root.sddmRef.powerOff()
            }
        }
    }

    Text {
        anchors {
            horizontalCenter: parent.horizontalCenter
            bottom: parent.bottom
            bottomMargin: Math.round(30 * root.uiScale)
        }
        width: Math.min(parent.width * 0.4, implicitWidth)
        text: root.hostName.toUpperCase()
        // Drop the centered hostname on narrow outputs where it
        // could meet the footer chips (not hit at >=1280px wide).
        visible: root.hostName.length > 0 && root.width >= 900
        color: greeterColors.clockOnWallpaper
        font.family: greeterColors.fontFamily
        font.pixelSize: Math.round(12 * root.uiScale)
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        Accessible.role: Accessible.StaticText
        Accessible.ignored: true
    }
}
