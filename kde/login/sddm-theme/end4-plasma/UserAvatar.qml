import QtQuick
import QtQuick.Controls.Basic as QQC2

// One user in the picker: circular avatar (photo when the model
// provides a loadable icon, otherwise initials) with a primary ring
// on the selected user. The delegate also exposes the display data
// LoginCard reads from ListView.currentItem.
QQC2.Button {
    id: root

    property var themeColors
    property real uiScale: 1.0
    property string displayName: ""
    property string userName: ""
    property string iconSource: ""
    property bool selected: false

    readonly property int avatarSize: Math.round(72 * uiScale)
    readonly property bool showPhoto: avatarImage.status === Image.Ready

    implicitWidth: avatarSize
    implicitHeight: avatarSize
    padding: 0
    Accessible.name: qsTr("Log in as %1").arg(displayName.length > 0 ? displayName : userName)
    Accessible.role: Accessible.Button
    Accessible.checkable: true
    Accessible.checked: selected

    background: Item {
        // Selected ring: 2 px primary border offset by a gap rect.
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(4 * root.uiScale)
            radius: width / 2
            color: "transparent"
            border.width: 2
            border.color: root.themeColors ? root.themeColors.primary : "gray"
            visible: root.selected
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(2 * root.uiScale)
            radius: width / 2
            color: root.themeColors ? root.themeColors.focusRingGap : "transparent"
            visible: root.selected
        }
        // Focus ring (same double-ring language as the fields).
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(4 * root.uiScale)
            radius: width / 2
            color: "transparent"
            border.width: 2
            border.color: root.themeColors ? root.themeColors.focusRing : "gray"
            visible: root.activeFocus && !root.selected
        }
        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: root.themeColors ? root.themeColors.primaryContainer : "gray"
            border.width: 1
            border.color: root.themeColors ? root.themeColors.borderOnGlass : "gray"
        }
    }

    contentItem: Item {
        // Initials sit under the photo layer; they stay visible when
        // the icon is empty or fails to load.
        Text {
            anchors.centerIn: parent
            visible: !root.showPhoto
            text: {
                const name = root.displayName.length > 0 ? root.displayName : root.userName;
                return name.length > 0 ? name.charAt(0).toUpperCase() : "?";
            }
            color: root.themeColors ? root.themeColors.primaryContainerInk : "white"
            font.family: root.themeColors ? root.themeColors.fontFamily : ""
            font.pixelSize: Math.round(30 * root.uiScale)
            font.weight: Font.Medium
        }
        Item {
            anchors.fill: parent
            clip: true
            Image {
                id: avatarImage
                anchors.fill: parent
                source: {
                    const src = root.iconSource;
                    if (src.length === 0)
                        return "";
                    if (src.startsWith("file://") || src.startsWith("/") || src.startsWith(":"))
                        return src.startsWith("/") ? "file://" + src : src;
                    return Qt.resolvedUrl(src);
                }
                sourceSize.width: root.avatarSize
                sourceSize.height: root.avatarSize
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                visible: root.showPhoto
            }
        }
    }
}
