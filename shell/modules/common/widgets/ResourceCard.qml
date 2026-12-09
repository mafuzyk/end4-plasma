import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: root

    required property string label
    required property string iconText
    required property var iconShape
    required property real value
    required property string sublabel
    property color sublabelColor: Appearance.colors.colOnSurfaceVariant
    property var sublabelCandidates: []
    property int cardWidth: 150 
    property string valueText: ""

    width: cardWidth
    height: 96 
    radius: 16 
    
    color: Appearance.colors.colSurfaceContainerLow

    // Resource cards live inside StyledPopup, whose painted background is
    // colUiPopupBackground (opaque black in OLED). Measure the on-colors against
    // that composited card surface instead of the palette's light-scheme roles.
    readonly property color surfaceColor: Appearance.colors.compositePopupSurface(color)
    readonly property color contentColor: Appearance.colors.readableOn(surfaceColor, Appearance.colors.colOnSurface)
    readonly property color sublabelContentColor: root.sublabelCandidates.length > 0
        ? readableAccent(root.sublabelColor, root.sublabelCandidates, 4.5)
        : Appearance.colors.readableOn(surfaceColor, root.sublabelColor)
    readonly property color errorAccentColor: readableAccent(
        Appearance.colors.colError,
        [Appearance.m3colors.m3errorContainer, Appearance.m3colors.m3onErrorContainer, Appearance.m3colors.m3onError])

    function readableAccent(preferred, candidates, threshold = 3) {
        return Appearance.colors.readableAccentOn(root.surfaceColor, preferred, candidates, threshold)
    }

    function usageColor(v) {
        if (v > 0.9) return root.errorAccentColor
        if (v > 0.6) return readableAccent(
            Appearance.colors.colTertiary,
            [Appearance.m3colors.m3tertiaryFixed, Appearance.m3colors.m3tertiaryFixedDim, Appearance.m3colors.m3onTertiaryContainer])
        return readableAccent(
            Appearance.colors.colPrimary,
            [Appearance.m3colors.m3primaryFixedDim, Appearance.m3colors.m3primaryFixed, Appearance.m3colors.m3onPrimaryContainer])
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 12
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: -4
            spacing: 0

            MaterialShapeWrappedMaterialSymbol {
                shape: root.iconShape
                text: root.iconText
                iconSize: Appearance.font.pixelSize.huge
                implicitSize: 28
                color: "transparent" // I know that you are going to give me color one day =P
                colSymbol: root.usageColor(root.value)
                Layout.alignment: Qt.AlignVCenter
            }

            Item { Layout.fillWidth: true }

            StyledText {
                text: root.valueText !== "" ? root.valueText : `${Math.round(root.value * 100)}%`
                font.pixelSize: Appearance.font.pixelSize.large || 18
                font.weight: Font.Bold
                font.features: { "tnum": 1 }
                color: root.contentColor
                Layout.alignment: Qt.AlignVCenter
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 1

            StyledText {
                text: root.label
                font.pixelSize: Appearance.font.pixelSize.small
                font.weight: Font.Medium
                color: root.contentColor
                Layout.fillWidth: true
                elide: Text.ElideRight
            }

            StyledText {
                text: root.sublabel
                font.pixelSize: Appearance.font.pixelSize.smallest || 10
                color: root.sublabelContentColor
                font.features: { "tnum": 1 }
                Layout.fillWidth: true
                elide: Text.ElideRight
            }
        }

        StyledProgressBar {
            Layout.fillWidth: true
            value: root.value
            highlightColor: root.usageColor(root.value)
            valueBarHeight: 6 

        }
    }

    border.width: root.value > 0.9 ? 1.5 : 0
    border.color: root.value > 0.9 ? root.errorAccentColor : "transparent"
}