import qs.modules.common
import QtQuick
import QtQuick.Layouts

Item {
    id: root
    default property list<Item> items
    property real bigRadius: Appearance.rounding.normal
    property real smallRadius: Appearance.rounding.unsharpenmore
    property color bgcolor: Appearance.colors.colLayer1
    property real itemVerticalPadding: 24
    property bool glass: false
    Layout.fillWidth: true
    implicitHeight: col.implicitHeight

    ColumnLayout {
        id: col
        anchors.fill: parent
        spacing: 2

        Repeater {
            model: root.items.length
            delegate: Rectangle {
                required property int index
                readonly property var sourceItem: root.items[index] ?? null
                readonly property bool sourceVisible: sourceItem?.visible ?? true
                readonly property bool isFirst: {
                    for (let i = 0; i < index; i++) {
                        if (root.items[i]?.visible ?? true) return false;
                    }
                    return true;
                }
                readonly property bool isLast: {
                    for (let i = index + 1; i < root.items.length; i++) {
                        if (root.items[i]?.visible ?? true) return false;
                    }
                    return true;
                }
                visible: sourceVisible
                Layout.fillWidth: true
                implicitHeight: sourceVisible ? (sourceItem?.implicitHeight ?? 0) + root.itemVerticalPadding : 0
                color: root.bgcolor

                WindowGlass {
                    anchors.fill: parent
                    glassEnabled: root?.glass ?? false
                    topLeftRadius: parent.topLeftRadius
                    topRightRadius: parent.topRightRadius
                    bottomLeftRadius: parent.bottomLeftRadius
                    bottomRightRadius: parent.bottomRightRadius
                    tint: root?.bgcolor ?? "transparent"
                }
                topLeftRadius:     isFirst ? root.bigRadius : root.smallRadius
                topRightRadius:    isFirst ? root.bigRadius : root.smallRadius
                bottomLeftRadius:  isLast  ? root.bigRadius : root.smallRadius
                bottomRightRadius: isLast  ? root.bigRadius : root.smallRadius

                Component.onCompleted: {
                    const child = sourceItem
                    if (child) {
                        child.parent = contentArea
                        child.Layout.fillWidth = true
                    }
                }

                ColumnLayout {
                    id: contentArea
                    anchors { fill: parent; margins: 8 }
                    spacing: 0
                }
            }
        }
    }
}