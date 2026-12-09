import QtQuick
import QtQuick.Controls.Basic as QQC2

// Circular power-action button (suspend / reboot / power off).
// Icon-only by design; the accessible name is the label.
QQC2.Button {
    id: root

    property var themeColors
    property real uiScale: 1.0
    // Bundled SVG, dark/light pair chosen by the caller via palette.
    property string iconSource: ""

    readonly property int buttonSize: Math.round(44 * uiScale)

    implicitWidth: buttonSize
    implicitHeight: buttonSize
    // Inset the glyph; the keyboard/pointer hit target remains 44 px.
    padding: Math.round(11 * uiScale)
    hoverEnabled: true

    background: Item {
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(4 * root.uiScale)
            radius: width / 2
            color: "transparent"
            border.width: 2
            border.color: root.themeColors ? root.themeColors.focusRing : "gray"
            visible: root.activeFocus
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(2 * root.uiScale)
            radius: width / 2
            color: root.themeColors ? root.themeColors.focusRingGap : "transparent"
            visible: root.activeFocus
        }
        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: root.themeColors ? root.themeColors.card : "gray"
            border.width: 1
            border.color: root.themeColors ? root.themeColors.borderOnGlass : "gray"
            opacity: root.enabled ? 1.0 : 0.55
        }
    }

    contentItem: Image {
        source: root.iconSource
        sourceSize.width: Math.round(22 * root.uiScale)
        sourceSize.height: Math.round(22 * root.uiScale)
        fillMode: Image.PreserveAspectFit
        smooth: true
        opacity: root.enabled ? 1.0 : 0.55
    }
}
