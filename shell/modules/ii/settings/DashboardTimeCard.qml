import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import qs.services
import qs.modules.common
import qs.modules.common.widgets

DashboardCard {
    id: root

    property string title: ""
    property string icon: "schedule"
    property var tileShape: MaterialShape.Shape.Sunny

    readonly property var formatControl: SettingsQuickControls.controls["general:Format"]
    readonly property var secondsControl: SettingsQuickControls.controls["general:Second precision"]
    readonly property var dateControl: SettingsQuickControls.controls["general:Show date"]
    readonly property string currentFormat: String(formatControl.get() ?? "")
    readonly property bool showSeconds: !!secondsControl.get()
    readonly property bool showDate: !!dateControl.get()
    readonly property int contentMargin: 18

    tint: Appearance.colors.colPrimaryContainer

    Item {
        anchors.fill: parent
        layer.enabled: true
        layer.effect: OpacityMask {
            maskSource: Rectangle {
                width: root.width
                height: root.height
                radius: root.cardRadius
            }
        }

        MaterialShape {
            shape: MaterialShape.Shape.Sunny
            implicitSize: root.height * 1.1
            color: Appearance.colors.colPrimary
            anchors.right: parent.right
            anchors.rightMargin: -implicitSize * 0.2
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    RowLayout {
        anchors.fill: parent
        anchors.margins: root.contentMargin
        spacing: 18

        ColumnLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.fillHeight: true
            spacing: 0

            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                MaterialShapeWrappedMaterialSymbol {
                    shape: root.tileShape
                    text: root.icon
                    iconSize: 22
                    fill: 1
                    padding: 9
                    color: Appearance.colors.colPrimary
                    colSymbol: Appearance.colors.colOnPrimary
                }

                DashboardCardLabel {
                    Layout.fillWidth: true
                    text: root.title
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.DemiBold
                    color: Appearance.colors.colOnPrimaryContainer
                }
            }

            Item { Layout.fillHeight: true }

            DashboardCardLabel {
                visible: root.showDate
                Layout.fillWidth: true
                text: Qt.locale().toString(DateTime.clock.date, "dddd, MMMM d")
                font.pixelSize: Appearance.font.pixelSize.larger
                font.weight: Font.Medium
                color: Appearance.colors.colPrimary
            }

            RowLayout {
                id: timeRow
                spacing: 8

                StyledText {
                    id: timeLabel
                    Layout.minimumWidth: 0
                    text: DateTime.use12HourFormat ? DateTime.time.replace(/\s*[ap]\.?\s?m\.?\s*$/i, "") : DateTime.time
                    color: Appearance.colors.colOnPrimaryContainer
                    font {
                        pixelSize: Math.max(1, Math.min(84, Math.floor(84 * timeRow.clockWidth / Math.max(1, timeMetrics.advanceWidth))))
                        weight: Config.options.background.widgets.clock.digital.font.weight
                        family: Config.options.background.widgets.clock.digital.font.family
                        variableAxes: ({
                            "wdth": Config.options.background.widgets.clock.digital.font.width,
                            "ROND": Config.options.background.widgets.clock.digital.font.roundness
                        })
                    }
                }

                readonly property real clockWidth: root.width - 2 * root.contentMargin
                    - (timeDetails.visible ? timeDetails.implicitWidth + spacing : 0)

                TextMetrics {
                    id: timeMetrics
                    text: timeLabel.text
                    font.family: timeLabel.font.family
                    font.weight: timeLabel.font.weight
                    font.variableAxes: timeLabel.font.variableAxes
                    font.pixelSize: 84
                }

                ColumnLayout {
                    id: timeDetails
                    visible: root.showSeconds || DateTime.use12HourFormat
                    Layout.alignment: Qt.AlignBottom
                    Layout.bottomMargin: Math.min(14, timeLabel.font.pixelSize / 6)
                    spacing: 0

                    StyledText {
                        visible: root.showSeconds
                        text: Qt.locale().toString(DateTime.clock.date, "ss")
                        font.pixelSize: 30
                        font.weight: Font.Medium
                        color: Appearance.colors.colOnPrimaryContainer
                        opacity: 0.8
                    }
                    StyledText {
                        visible: DateTime.use12HourFormat
                        text: Qt.locale().toString(DateTime.clock.date, "AP")
                        font.pixelSize: Appearance.font.pixelSize.larger
                        font.weight: Font.DemiBold
                        color: Appearance.colors.colPrimary
                    }
                }
            }
        }
    }
}
