import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

DashboardCard {
    id: root

    property string controlKey: ""
    property string title: ""
    property string icon: "auto_awesome"
    property var tileShape: MaterialShape.Shape.SoftBurst
    property var override: null

    readonly property var control: override ?? SettingsQuickControls.controls[controlKey] ?? null
    readonly property var currentValue: control ? control.get() : null
    readonly property bool inactive: ColorSchemes.current !== ""

    readonly property var allOptions: control?.options ?? []
    readonly property bool compact: width < 560

    tint: Appearance.colors.colSecondaryContainer

    component Pill: RippleButton {
        id: pill
        property var card: null
        property var option: ({})

        readonly property bool selected: card.currentValue === option.value

        implicitHeight: 40
        horizontalPadding: 8
        buttonRadius: 14
        colBackground: selected ? Appearance.colors.colSecondary : Qt.rgba(1, 1, 1, 0.12)
        colBackgroundHover: selected ? Appearance.colors.colSecondary : Qt.rgba(1, 1, 1, 0.22)
        colRipple: Qt.rgba(1, 1, 1, 0.3)
        downAction: () => {
            const value = option.value;
            const control = card.control;
            Qt.callLater(() => control.set(value));
        }

        contentItem: RowLayout {
            spacing: 6

            MaterialSymbol {
                visible: text !== "" && pill.width >= 84
                text: pill.option.icon
                iconSize: 18
                fill: pill.selected ? 1 : 0
                color: pill.selected ? Appearance.colors.colOnSecondary : Appearance.colors.colOnSecondaryContainer
            }
            DashboardCardLabel {
                Layout.fillWidth: true
                maximumLineCount: 1
                horizontalAlignment: Text.AlignHCenter
                text: pill.option.displayName
                font.pixelSize: Appearance.font.pixelSize.small
                font.weight: Font.Medium
                color: pill.selected ? Appearance.colors.colOnSecondary : Appearance.colors.colOnSecondaryContainer
            }
        }
    }

    GridLayout {
        anchors.fill: parent
        anchors.margins: 12
        columns: root.compact ? 1 : 2
        columnSpacing: 12
        rowSpacing: 8

        Rectangle {
            Layout.fillWidth: root.compact
            Layout.fillHeight: !root.compact
            Layout.preferredWidth: root.compact ? -1 : 300
            Layout.maximumWidth: root.compact ? Infinity : 300
            Layout.preferredHeight: root.compact ? 40 : -1
            radius: 18
            color: "transparent"

            RowLayout {
                anchors.fill: parent
                anchors.margins: 14
                spacing: 12

                MaterialShapeWrappedMaterialSymbol {
                    Layout.alignment: Qt.AlignVCenter
                    shape: root.tileShape
                    text: root.icon
                    iconSize: 26
                    fill: 1
                    padding: 11
                    color: Appearance.colors.colSecondary
                    colSymbol: Appearance.colors.colOnSecondary
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 0

                    DashboardCardLabel {
                        Layout.fillWidth: true
                        maximumLineCount: 1
                        text: root.title
                        font.pixelSize: Appearance.font.pixelSize.larger
                        font.weight: Font.DemiBold
                        color: Appearance.colors.colOnSecondaryContainer
                    }
                    StyledText {
                        visible: !root.compact
                        Layout.fillWidth: true
                        text: Translation.tr("How colors are made from your wallpaper")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colOnSecondaryContainer
                        opacity: 0.75
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                }
            }
        }

        Flickable {
            id: optionsFlick
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 40
            clip: true
            contentWidth: width
            contentHeight: optionsGrid.implicitHeight
            flickableDirection: Flickable.VerticalFlick
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height

            GridLayout {
                id: optionsGrid
                width: optionsFlick.width
                y: Math.max(0, (optionsFlick.height - height) / 2)
                columnSpacing: 8
                rowSpacing: 8
                columns: Math.max(1, Math.min(Math.ceil(root.allOptions.length / 2),
                    Math.floor((width + columnSpacing) / (96 + columnSpacing))))

                Repeater {
                    model: root.allOptions

                    delegate: Pill {
                        required property var modelData

                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.preferredWidth: 1
                        card: root
                        option: modelData
                    }
                }
            }
        }
    }
}
