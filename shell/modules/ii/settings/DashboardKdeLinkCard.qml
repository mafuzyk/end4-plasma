import QtQuick
import QtQuick.Layouts
import Quickshell
import qs
import qs.modules.common
import qs.modules.common.widgets
/**
 * Card that opens one KDE System Settings module (KCM).
 *
 * KWin owns most of the compositor configuration, so where the Hyprland port
 * hid a card we point at the equivalent KCM instead of leaving a hole. The
 * command is the same one a user would type: `systemsettings kcm_...`.
 */
DashboardCard {
    id: root
    property string title: ""
    property string subtitle: ""
    property string icon: "settings"
    property string kcm: ""
    property var tileShape: MaterialShape.Shape.Cookie6Sided
    readonly property bool hovered: cardMouse.containsMouse
    readonly property color onTint: Appearance.colors.colOnSecondaryContainer
    // Same container surface as the native Plasma cards so the group reads as
    // one family; hover adds the primary outline the other link cards used.
    tint: hovered
        ? Appearance.colors.colSecondaryContainerHover
        : Appearance.colors.colSecondaryContainer
    border.width: hovered ? 1 : 0
    border.color: Appearance.colors.colPrimary
    implicitHeight: content.implicitHeight + content.anchors.margins * 2
    Behavior on tint {
        ColorAnimation { duration: 140 }
    }
    function launch(): void {
        if (root.kcm.length > 0)
            Quickshell.execDetached(["systemsettings", root.kcm]);
    }
    ColumnLayout {
        id: content
        anchors.fill: parent
        anchors.margins: 14
        spacing: 8
        Item { Layout.fillHeight: true }
        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            MaterialShapeWrappedMaterialSymbol {
                shape: root.tileShape
                text: root.icon
                iconSize: 22
                fill: 1
                padding: 9
                color: Appearance.colors.colSecondary
                colSymbol: Appearance.colors.colOnSecondary
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 2
                StyledText {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: root.title
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.DemiBold
                    color: root.onTint
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                StyledText {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: root.subtitle
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: root.onTint
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    visible: text.length > 0
                }
            }
            MaterialSymbol {
                Layout.alignment: Qt.AlignTop
                text: "open_in_new"
                iconSize: 20
                fill: 1
                color: root.hovered ? Appearance.colors.colPrimary : root.onTint
            }
        }
        Item { Layout.fillHeight: true }
    }
    MouseArea {
        id: cardMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.launch()
    }
}
