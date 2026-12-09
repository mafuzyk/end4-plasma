import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3

PlasmaComponents3.Button {
    id: root

    property bool emphasized: false
    readonly property color face: emphasized ? End4Tokens.primary : End4Tokens.surface
    readonly property color ink: emphasized
        ? End4Tokens.readable(End4Tokens.onPrimary, face, 1)
        : End4Tokens.islandInk

    implicitHeight: End4Tokens.controlSize
    implicitWidth: text.length > 0 ? Math.max(implicitHeight, faceRow.implicitWidth + 2 * Kirigami.Units.smallSpacing) : implicitHeight

    background: Rectangle {
        radius: height / 2
        color: root.down ? Qt.tint(root.face, Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.18))
            : root.hovered ? Qt.tint(root.face, Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.10))
            : root.face
        border.width: root.visualFocus ? 2 : 1
        border.color: root.visualFocus ? root.ink
            : Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.24)
        opacity: root.enabled ? 1 : 0.5
    }

    contentItem: Item {
        RowLayout {
            id: faceRow
            anchors.centerIn: parent
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                Layout.preferredWidth: Math.round(End4Tokens.controlSize * 0.48)
                Layout.preferredHeight: Layout.preferredWidth
                source: root.icon.name
                color: root.ink
                isMask: true
                opacity: root.enabled ? 1 : 0.55
            }

            PlasmaComponents3.Label {
                visible: root.text.length > 0
                text: root.text.replace(/&(&?)/g, "$1")
                color: root.ink
                opacity: root.enabled ? 1 : 0.55
                font: root.font
            }
        }
    }
}
