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
    readonly property bool hovered: cardHover.hovered || activeFocus
    objectName: "plasma-link-" + kcm
    activeFocusOnTab: true
    Accessible.role: Accessible.Link
    Accessible.name: title
    Accessible.description: subtitle
    Accessible.onPressAction: root.launch()
    Keys.onReturnPressed: root.launch()
    Keys.onSpacePressed: root.launch()
    readonly property color surface: Appearance.colors.compositeUiSurface(root.color)
    readonly property color onTint: Appearance.colors.readableOn(root.surface, Appearance.colors.colOnLayer1)
    tint: hovered ? Appearance.colors.colLayer1Hover : Appearance.colors.colLayer1
    border.width: 1
    border.color: hovered ? Appearance.colors.colPrimary : Appearance.colors.colOutlineVariant
    implicitHeight: content.implicitHeight + content.anchors.margins * 2
    Behavior on tint {
        ColorAnimation { duration: 140 }
    }
    function launch(): void {
        if (root.kcm.length > 0)
            Quickshell.execDetached(["systemsettings", root.kcm]);
    }
    Item {
        id: contents
        anchors.fill: parent
        RowLayout {
            id: content
            anchors.centerIn: parent
            width: Math.max(0, parent.width - anchors.margins * 2)
            anchors.margins: 12
            spacing: 8
            MaterialShapeWrappedMaterialSymbol {
                shape: root.tileShape
                text: root.icon
                iconSize: 17
                fill: 1
                padding: 6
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
                    font.pixelSize: Appearance.font.pixelSize.normal
                    font.weight: Font.DemiBold
                    color: root.onTint
                    wrapMode: Text.Wrap
                }
                StyledText {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: root.subtitle
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: root.onTint
                    wrapMode: Text.Wrap
                    visible: text.length > 0
                }
            }
            MaterialSymbol {
                Layout.alignment: Qt.AlignTop
                text: "open_in_new"
                iconSize: 16
                fill: 1
                color: root.hovered ? Appearance.colors.readableOn(root.surface, Appearance.colors.colPrimary) : root.onTint
            }
        }
    }
    HoverHandler { id: cardHover; cursorShape: Qt.PointingHandCursor }
    TapHandler { onTapped: root.launch() }
}
