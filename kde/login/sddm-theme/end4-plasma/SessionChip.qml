import QtQuick
import QtQuick.Controls.Basic as QQC2

// Bottom-left session pill. A styled ComboBox over sessionModel:
// Tab reaches it, Enter/Space opens the list, arrows + Enter pick
// (all native ComboBox keyboard behavior). textRole "name" matches
// the role SDDM's SessionModel exposes.
QQC2.ComboBox {
    id: root

    property var themeColors
    property real uiScale: 1.0

    textRole: "name"
    editable: false
    hoverEnabled: true
    implicitHeight: Math.round(44 * uiScale)
    implicitWidth: Math.max(Math.round(190 * uiScale), contentItem.implicitWidth + Math.round(72 * uiScale))
    font.family: themeColors ? themeColors.fontFamily : ""
    font.pixelSize: Math.round(14 * uiScale)
    Accessible.name: qsTr("Desktop session: %1").arg(currentText.length > 0 ? currentText : qsTr("none"))
    Accessible.role: Accessible.ComboBox
    Accessible.expanded: popup.visible

    background: Item {
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(4 * root.uiScale)
            radius: height / 2
            color: "transparent"
            border.width: 2
            border.color: root.themeColors ? root.themeColors.focusRing : "gray"
            visible: root.activeFocus
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Math.round(2 * root.uiScale)
            radius: height / 2
            color: root.themeColors ? root.themeColors.focusRingGap : "transparent"
            visible: root.activeFocus
        }
        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: root.themeColors ? root.themeColors.card : "gray"
            border.width: 1
            border.color: root.themeColors ? root.themeColors.borderOnGlass : "gray"
            opacity: root.enabled ? 1.0 : 0.55
        }
    }

    contentItem: Row {
        spacing: Math.round(8 * root.uiScale)
        leftPadding: Math.round(16 * root.uiScale)

        Image {
            anchors.verticalCenter: parent.verticalCenter
            source: root.themeColors ? Qt.resolvedUrl(root.themeColors.light ? "assets/icon-monitor-light.svg" : "assets/icon-monitor-dark.svg") : ""
            sourceSize.width: Math.round(18 * root.uiScale)
            sourceSize.height: Math.round(18 * root.uiScale)
            fillMode: Image.PreserveAspectFit
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(root.width - Math.round(84 * root.uiScale), implicitWidth)
            text: root.currentText
            color: root.themeColors ? root.themeColors.onSurface : "black"
            font: root.font
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
        }
    }

    indicator: Image {
        x: root.width - width - Math.round(14 * root.uiScale)
        anchors.verticalCenter: parent.verticalCenter
        source: root.themeColors ? Qt.resolvedUrl(root.themeColors.light ? "assets/icon-chevron-down-light.svg" : "assets/icon-chevron-down-dark.svg") : ""
        sourceSize.width: Math.round(18 * root.uiScale)
        sourceSize.height: Math.round(18 * root.uiScale)
        fillMode: Image.PreserveAspectFit
        opacity: root.enabled ? 1.0 : 0.55
    }

    popup: QQC2.Popup {
        y: -implicitHeight - Math.round(8 * root.uiScale)
        width: Math.max(root.width, implicitWidth)
        implicitHeight: Math.min(contentItem.implicitHeight + Math.round(16 * root.uiScale), Math.round(320 * root.uiScale))
        padding: Math.round(4 * root.uiScale)

        background: Rectangle {
            radius: Math.round(16 * root.uiScale)
            color: root.themeColors ? root.themeColors.card : "white"
            border.width: 1
            border.color: root.themeColors ? root.themeColors.borderOnGlass : "gray"
        }

        contentItem: ListView {
            clip: true
            implicitHeight: contentHeight
            model: root.popup.visible ? root.model : null
            currentIndex: root.highlightedIndex
            boundsBehavior: Flickable.StopAtBounds

            delegate: QQC2.ItemDelegate {
                required property int index
                required property string name

                width: ListView.view.width
                height: Math.round(44 * root.uiScale)
                highlighted: ListView.isCurrentItem
                Accessible.name: name

                background: Rectangle {
                    radius: Math.round(10 * root.uiScale)
                    color: parent.highlighted && root.themeColors ? root.themeColors.primaryContainer : "transparent"
                }
                contentItem: Text {
                    text: name
                    color: root.themeColors ? root.themeColors.onSurface : "black"
                    font: root.font
                    elide: Text.ElideRight
                    verticalAlignment: Text.AlignVCenter
                }
                onClicked: {
                    root.currentIndex = index;
                    root.popup.close();
                }
            }
        }
    }
}
