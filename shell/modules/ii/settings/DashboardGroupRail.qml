import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

Flickable {
    id: root

    property var groups: []
    property string current: ""
    property var dimmed: ({})
    readonly property real speed: Math.max(0.5, Config.options.settings.animationSpeed ?? 1)
    readonly property int minGap: 6
    readonly property int maxGap: 14
    readonly property int edgePadding: 5
    readonly property real boxSize: Math.min(Math.max(0, width - 2 * edgePadding), Math.max(44, Math.min(64, (height - 2 * edgePadding - minGap * (groups.length - 1)) / Math.max(1, groups.length))))
    // Center the stack when it fits, otherwise pin it to the top padding so the
    // first pill is never clipped by the viewport at contentY 0.
    readonly property real stackHeight: stack.implicitHeight + 2 * edgePadding
    readonly property real stackY: stackHeight <= height
        ? Math.max(edgePadding, (height - stack.implicitHeight) / 2)
        : edgePadding

    signal picked(string id)

    clip: true
    boundsBehavior: Flickable.StopAtBounds
    flickableDirection: Flickable.VerticalFlick
    interactive: contentHeight > height
    contentWidth: width
    contentHeight: stack.implicitHeight + 2 * edgePadding

    ColumnLayout {
        id: stack
        y: root.stackY
        width: root.width
        spacing: root.groups.length > 1 ? Math.min(root.maxGap, Math.max(root.minGap, (root.height - 2 * root.edgePadding - root.boxSize * root.groups.length) / (root.groups.length - 1))) : 0
    }

    Repeater {
        parent: stack
        model: root.groups

        delegate: Item {
            id: box

            required property var modelData
            readonly property bool on: root.current === modelData.id
            readonly property bool dim: root.dimmed[modelData.id] ?? false

            Layout.alignment: Qt.AlignHCenter
            implicitWidth: Math.min(root.contentWidth - 2 * root.edgePadding,
                Math.max(root.boxSize, badge.visible ? badgeText.implicitWidth + 14 : 0))
            implicitHeight: Math.max(root.boxSize, buttonContent.implicitHeight)
            opacity: dim ? 0.35 : 1

            Behavior on opacity {
                NumberAnimation { duration: 150 }
            }

            Item {
                id: lift
                anchors.fill: parent

                StyledRectangularShadow {
                    target: plate
                    opacity: box.on ? 1 : 0

                    Behavior on opacity {
                        NumberAnimation { duration: 200 }
                    }
                }

                Rectangle {
                    id: plate
                    anchors.fill: parent
                    radius: button.buttonRadius
                    color: "transparent"
                }

                RippleButton {
                    id: button
                    anchors.fill: parent
                    padding: 0
                    topPadding: 0
                    bottomPadding: 0
                    leftPadding: 0
                    rightPadding: 0
                    toggled: box.on
                    buttonRadius: box.on ? 22 : 14
                    colBackground: box.modelData.container
                    colBackgroundHover: ColorUtils.mix(box.modelData.container, box.modelData.onContainer, 0.9)
                    colRipple: ColorUtils.mix(box.modelData.container, box.modelData.onContainer, 0.8)
                    colBackgroundToggled: box.modelData.accent
                    colBackgroundToggledHover: ColorUtils.mix(box.modelData.accent, box.modelData.onAccent, 0.9)
                    colRippleToggled: ColorUtils.mix(box.modelData.accent, box.modelData.onAccent, 0.8)
                    onClicked: root.picked(box.modelData.id)

                    Behavior on buttonRadius {
                        SpringAnimation { spring: 4 * root.speed; damping: 0.22 }
                    }

                    contentItem: ColumnLayout {
                        id: buttonContent
                        spacing: 1

                        MaterialSymbol {
                            Layout.alignment: Qt.AlignHCenter
                            Layout.topMargin: badge.visible ? 16 : 8
                            text: box.modelData.icon
                            iconSize: Appearance.font.pixelSize.huge
                            fill: box.on ? 1 : 0
                            rotation: box.modelData.rotation ?? 0
                            color: box.on ? box.modelData.onAccent : box.modelData.onContainer
                        }

                        StyledText {
                            Layout.alignment: Qt.AlignHCenter
                            Layout.bottomMargin: 8
                            Layout.preferredWidth: box.width - 8
                            Layout.maximumWidth: box.width - 8
                            Layout.fillWidth: false
                            text: box.modelData.name
                            font.pixelSize: Appearance.font.pixelSize.smallest
                            font.weight: Font.DemiBold
                            color: box.on ? box.modelData.onAccent : box.modelData.onContainer
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }
                    }

                    HoverHandler { id: buttonHover }

                    StyledToolTip {
                        extraVisibleCondition: false
                        alternativeVisibleCondition: buttonHover.hovered
                        text: box.modelData.name
                    }
                }

                Rectangle {
                    id: badge
                    visible: box.modelData.count > 0
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.margins: 2
                    implicitHeight: Math.max(20, badgeText.implicitHeight + 4)
                    implicitWidth: Math.min(Math.max(0, box.width - 4), Math.max(20, badgeText.implicitWidth + 10))
                    radius: height / 2
                    color: Appearance.m3colors.m3surfaceContainerHighest

                    StyledText {
                        id: badgeText
                        anchors.centerIn: parent
                        width: Math.max(0, badge.width - 10)
                        text: box.modelData.count > 99 ? "99+" : box.modelData.count
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        font.weight: Font.Bold
                        color: Appearance.m3colors.m3onSurface
                    }
                }
            }
        }
    }

}
