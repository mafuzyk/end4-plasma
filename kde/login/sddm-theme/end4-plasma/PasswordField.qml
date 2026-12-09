import QtQuick
import QtQuick.Controls.Basic as QQC2

// Pill password field. Customized control, hence the style-specific
// Basic import scoped to this file (and the other files that override
// control internals). No reveal-password affordance by design.
QQC2.TextField {
    id: root

    signal escapePressed

    property var themeColors
    property real uiScale: 1.0
    property bool errorState: false

    echoMode: TextInput.Password
    passwordCharacter: "•"
    placeholderText: qsTr("Password")
    color: themeColors ? (errorState ? themeColors.errorContainerInk : themeColors.onSurface) : "black"
    selectionColor: themeColors ? themeColors.primary : "gray"
    selectedTextColor: themeColors ? themeColors.primaryInk : "white"
    placeholderTextColor: themeColors ? themeColors.onSurfaceVariant : "gray"
    font.family: themeColors ? themeColors.fontFamily : ""
    font.pixelSize: Math.round(16 * uiScale)
    leftPadding: Math.round(20 * uiScale)
    rightPadding: Math.round(20 * uiScale)
    topPadding: Math.round(14 * uiScale)
    bottomPadding: Math.round(14 * uiScale)
    implicitHeight: Math.round(52 * uiScale)
    Accessible.name: qsTr("Password, secure text entry")
    Accessible.role: Accessible.EditableText

    Keys.onEscapePressed: (event) => {
        root.clear();
        root.escapePressed();
        event.accepted = true;
    }

    background: Item {
        // Double-ring focus indicator: gap rect filled with the ring
        // gap color behind the pill, ring drawn around it.
        Rectangle {
            id: focusRingRect
            anchors.fill: parent
            anchors.margins: -Math.round(4 * root.uiScale)
            radius: height / 2
            color: "transparent"
            border.width: 2
            border.color: root.themeColors ? root.themeColors.focusRing : "#888888"
            visible: root.activeFocus && root.themeColors !== null
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(2 * root.uiScale)
            radius: height / 2
            color: root.themeColors ? root.themeColors.focusRingGap : "transparent"
            visible: root.activeFocus && root.themeColors !== null
            z: focusRingRect.z - 1
        }
        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: root.themeColors ? (root.errorState ? root.themeColors.errorContainer : root.themeColors.field) : "white"
            border.width: root.errorState ? 2 : 1
            border.color: {
                if (!root.themeColors)
                    return "gray";
                if (root.errorState)
                    return root.themeColors.error;
                return root.themeColors.outline;
            }
        }
    }
}
