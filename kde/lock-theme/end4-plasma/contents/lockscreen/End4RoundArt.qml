import QtQuick
import Qt5Compat.GraphicalEffects
import org.kde.kirigami as Kirigami

Rectangle {
    id: root

    required property string fallbackIcon
    property url source
    readonly property bool canMask: GraphicsInfo.api !== GraphicsInfo.Software
    radius: height / 2
    color: Qt.tint(End4Tokens.primaryContainer,
                   Qt.rgba(End4Tokens.islandInk.r, End4Tokens.islandInk.g, End4Tokens.islandInk.b, 0.12))

    Kirigami.Icon {
        anchors.centerIn: parent
        width: Math.round(parent.width * 0.58)
        height: width
        source: root.fallbackIcon
        color: End4Tokens.readable(End4Tokens.onPrimaryContainer, root.color, 1)
        isMask: true
        visible: !root.canMask || photo.status !== Image.Ready
    }

    Image {
        id: photo
        anchors.fill: parent
        source: root.canMask ? root.source : ""
        sourceSize: Qt.size(Math.ceil(width * Screen.devicePixelRatio), Math.ceil(height * Screen.devicePixelRatio))
        asynchronous: true
        fillMode: Image.PreserveAspectCrop
        visible: root.canMask && status === Image.Ready
        layer.enabled: visible
        layer.effect: OpacityMask {
            maskSource: Rectangle {
                width: root.width
                height: root.height
                radius: root.radius
            }
        }
    }
}
