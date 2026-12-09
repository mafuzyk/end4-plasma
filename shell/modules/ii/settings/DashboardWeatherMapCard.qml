import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import qs.services
import qs.modules.common
import qs.modules.common.widgets

DashboardCard {
    id: root

    tint: Appearance.colors.colLayer1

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

        WorldMap {
            anchors.fill: parent
            anchors.margins: 12
            dotColor: Appearance.colors.colOutlineVariant
            markerColor: Appearance.colors.colPrimary
        }

        Rectangle {
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.margins: 14
            radius: Appearance.rounding.large
            color: Appearance.colors.colPrimaryContainer
            implicitWidth: Math.min(Math.max(0, parent.width - 28), infoRow.implicitWidth + 28)
            implicitHeight: infoRow.implicitHeight + 24

            GridLayout {
                id: infoRow
                readonly property bool compact: root.width < 500
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 14
                anchors.rightMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                columns: compact ? 2 : 3
                columnSpacing: 12
                rowSpacing: 8

                MaterialShapeWrappedMaterialSymbol {
                    shape: Weather.data.wCode === 800 ? MaterialShape.Shape.Sunny : MaterialShape.Shape.Cookie12Sided
                    text: Icons.getWeatherIcon(Weather.data.wCode) ?? "cloud"
                    iconSize: 28
                    fill: 1
                    padding: 10
                    color: Appearance.colors.colPrimary
                    colSymbol: Appearance.colors.colOnPrimary
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    StyledText {
                        text: Weather.data.temp || "--"
                        font.pixelSize: 28
                        font.weight: Font.DemiBold
                        color: Appearance.colors.colOnPrimaryContainer
                    }
                    DashboardCardLabel {
                        Layout.fillWidth: true
                        text: Weather.data.city + (Weather.data.description ? " · " + Weather.data.description : "")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colOnPrimaryContainer
                        opacity: 0.8
                    }
                }

                RowLayout {
                    Layout.columnSpan: infoRow.compact ? 2 : 1
                    Layout.fillWidth: infoRow.compact
                    spacing: 8

                    Repeater {
                        model: [
                            { icon: "humidity_percentage", value: Weather.data.humidity },
                            { icon: "air", value: Weather.data.wind }
                        ]

                        delegate: Rectangle {
                            required property var modelData

                            Layout.fillWidth: infoRow.compact
                            Layout.minimumWidth: 0
                            radius: height / 2
                            color: Qt.rgba(1, 1, 1, 0.12)
                            implicitHeight: Math.max(30, chipRow.implicitHeight + 8)
                            implicitWidth: chipRow.implicitWidth + 20

                            RowLayout {
                                id: chipRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 6
                                anchors.rightMargin: 6
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 4

                                MaterialSymbol {
                                    visible: root.width >= 260
                                    text: modelData.icon
                                    iconSize: 15
                                    color: Appearance.colors.colOnPrimaryContainer
                                }
                                DashboardCardLabel {
                                    Layout.fillWidth: true
                                    maximumLineCount: 1
                                    text: modelData.value
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnPrimaryContainer
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
