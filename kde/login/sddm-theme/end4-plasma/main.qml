import QtQuick

// Bootstrap only: wire the SDDM greeter context objects into the
// screen. main.qml is the MainScript named in metadata.desktop
// (installer requires this exact lowercase filename).
Item {
    LoginScreen {
        anchors.fill: parent
        sddmRef: sddm
        userModelRef: userModel
        sessionModelRef: sessionModel
        keyboardRef: typeof keyboard !== "undefined" ? keyboard : null
        configRef: config
        followBundledPreset: true
    }
}
