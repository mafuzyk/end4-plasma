import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Services.Mpris
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.background.widgets

AbstractBackgroundWidget {
    id: root

    property bool containerHidden: false
    readonly property bool isActuallyVisible: root.visible
        && !root.containerHidden
        && (!GlobalStates.screenLocked || root.visibleWhenLocked)

    VisualizerDemand { active: root.isActuallyVisible && (MprisController.activePlayer?.isPlaying ?? false) }

    configEntryName: "visualizer"

    // "bars" is the original Rectangle visualizer, the others are shaders/<style>.frag.qsb
    readonly property string style: configEntry.style ?? "bars"
    readonly property bool shaderStyle: ["aurora", "ring", "dots", "mirror"].includes(style)
    readonly property bool isRing: style === "ring"
    readonly property bool useCoverColors: shaderStyle && (configEntry.colorSource ?? "theme") === "cover"

    // Live size while the ring is being resized, written to the config on release
    property real ringSizeOverride: -1
    readonly property real ringSize: ringSizeOverride > 0 ? ringSizeOverride : (configEntry.ringSize ?? 380)
    readonly property real bandHeight: configEntry.height ?? 260
    readonly property real barsHeight: 240

    implicitWidth: isRing ? ringSize : screenWidth
    implicitHeight: isRing ? ringSize : shaderStyle ? bandHeight : barsHeight
    x: isRing ? targetX : 0
    y: isRing ? targetY : screenHeight - implicitHeight
    draggable: isRing && placementStrategy === "free" && !Config.options.background.widgetsLocked
    hoverEnabled: isRing

    function restoreXYBinding() {
        root.x = Qt.binding(() => root.isRing ? root.targetX : 0);
        root.y = Qt.binding(() => root.isRing ? root.targetY : root.screenHeight - root.implicitHeight);
        root.z = Qt.binding(() => root.targetZ);
    }

    // Palettes: color1 and color2 carry the shape, color3 the accent (peaks, fallback cover)
    readonly property var themePalette: {
        const c = Appearance.m3colors;
        switch (root.style) {
            case "aurora": return [c.m3primary, c.m3tertiary, c.m3secondary];
            case "ring": return [c.m3primary, c.m3tertiary, c.m3primaryContainer];
            case "dots": return [c.m3onBackground, c.m3primary, c.m3error];
            default: return [c.m3primary, c.m3primaryContainer, c.m3tertiary];
        }
    }
    readonly property var coverPalette: {
        if (!root.useCoverColors) return null;
        const lifted = VisualizerCover.liftedColors;
        if (!lifted) return null;
        return root.style === "dots" ? [root.themePalette[0], lifted[0], lifted[1]] : lifted;
    }
    readonly property var visualizerColors: (root.useCoverColors && root.coverPalette) ? root.coverPalette : root.themePalette

    // Cover art of the current track, shared across outputs when active
    readonly property MprisPlayer activePlayer: MprisController.activePlayer
    readonly property bool visualizerActive: root.isActuallyVisible
        && root.shaderStyle
        && (levelEngine.fade > 0 || (root.activePlayer?.isPlaying ?? false))
    readonly property bool needsCover: root.visualizerActive && (root.isRing || root.useCoverColors)
    readonly property bool needsPalette: root.visualizerActive && root.useCoverColors
    readonly property string coverUrl: root.needsCover ? VisualizerCover.coverUrl : ""

    function syncCoverDemand() {
        VisualizerCover.setDemand(root, root.needsCover, root.needsPalette);
    }

    onNeedsCoverChanged: syncCoverDemand()
    onNeedsPaletteChanged: syncCoverDemand()
    Component.onCompleted: syncCoverDemand()
    Component.onDestruction: VisualizerCover.setDemand(root, false, false)

    VisualizerEngine {
        id: levelEngine
        active: root.isActuallyVisible && root.shaderStyle
        sensitivity: root.configEntry.sensitivity ?? 1
    }

    Loader {
        anchors.fill: parent
        active: root.isActuallyVisible && root.style === "bars"
        sourceComponent: BarsVisualizer {}
    }

    Loader {
        anchors.fill: parent
        active: root.isActuallyVisible && root.shaderStyle
        sourceComponent: Item {
            // Ring: the cover is rendered into a texture only when ring is active with cover art
            Loader {
                id: ringCoverLoader
                active: root.isRing && root.visualizerActive && root.coverUrl.length > 0
                sourceComponent: Item {
                    readonly property bool ready: coverImage.status === Image.Ready
                    readonly property Item texture: coverTexture

                    Item {
                        id: coverItem
                        width: 512
                        height: 512
                        Image {
                            id: coverImage
                            anchors.fill: parent
                            source: root.coverUrl
                            fillMode: Image.PreserveAspectCrop
                            sourceSize: Qt.size(512, 512)
                            asynchronous: true
                            smooth: true
                        }
                    }
                    ShaderEffectSource {
                        id: coverTexture
                        sourceItem: coverItem
                        hideSource: true
                        visible: false
                    }
                }
            }

            // Tiny 1x1 texture fallback so ring.frag.qsb sampler2D never warns when no cover is ready
            Loader {
                id: emptyCoverLoader
                active: root.isRing && !(ringCoverLoader.item?.ready)
                sourceComponent: Image {
                    width: 1
                    height: 1
                    visible: false
                    source: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
                }
            }

            VisualizerShader {
                anchors.fill: parent
                style: root.style
                engine: levelEngine
                color1: root.visualizerColors[0]
                color2: root.visualizerColors[1]
                color3: root.visualizerColors[2]
                cover: (ringCoverLoader.item?.ready ? ringCoverLoader.item.texture : null) ?? emptyCoverLoader.item
                hasCover: ringCoverLoader.item?.ready ? 1 : 0
            }
        }
    }

    ResizeHandler {
        anchorItem: root
        hoverActive: root.containsMouse
        locked: Config.options.background.widgetsLocked || !root.isRing
        currentWidth: root.ringSize
        resizeMode: "diagonal"
        onResized: newValue => root.ringSizeOverride = Math.round(Math.min(Math.max(newValue, 200), 900))
        onResizeFinished: {
            if (root.ringSizeOverride > 0) root.configEntry.ringSize = root.ringSizeOverride;
            root.ringSizeOverride = -1;
        }
    }

    // Original visualizer: one rounded Rectangle per 12 px of screen width
    component BarsVisualizer: Item {
        id: bars

        readonly property list<real> points: GlobalStates.visualizerPoints

        property real barWidth: 4
        property real barSpacing: 8
        property real maxBarHeight: 220
        property real maxVisualizerValue: 1000
        property real smoothingDuration: 150

        readonly property int barCount: Math.max(1, Math.floor(root.screenWidth / (barWidth + barSpacing)))

        readonly property var smoothedPoints: {
            let raw = points
            if (!raw || raw.length === 0) return Array(barCount).fill(0)
            let count = barCount
            let mapped = new Array(count)
            let rawLenM1 = raw.length - 1

            for (let i = 0; i < count; i++) {
                let progress = i / (count - 1 || 1)
                let relPos = progress * rawLenM1
                let low = Math.floor(relPos)
                let high = Math.ceil(relPos)
                let mix = relPos - low
                mapped[i] = (raw[low] * (1 - mix)) + (raw[high] * (high < raw.length ? mix : 0))
            }

            let smoothed = new Array(count)
            let sW = 0.2
            for (let j = 0; j < count; j++) {
                let p = mapped[Math.max(0, j - 1)]
                let n = mapped[Math.min(count - 1, j + 1)]
                smoothed[j] = (p * sW) + (mapped[j] * (1.0 - 2 * sW)) + (n * sW)
            }
            return smoothed
        }

        property real activityOpacity: 0
        Behavior on activityOpacity {
            NumberAnimation { duration: 500; easing.type: Easing.OutCubic }
        }

        Timer {
            id: silenceTimer
            interval: 1000
            onTriggered: bars.activityOpacity = 0
        }

        onPointsChanged: {
            if (points.some(p => p > 0)) {
                bars.activityOpacity = 1.0
                silenceTimer.restart()
            }
        }

        Row {
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: bars.barSpacing
            opacity: bars.activityOpacity

            Behavior on opacity {
                NumberAnimation { duration: 400; easing.type: Easing.OutCubic }
            }

            Repeater {
                model: bars.barCount
                Rectangle {
                    required property int index
                    width: bars.barWidth
                    property real pointValue: {
                        const v = bars.smoothedPoints[index] ?? 0
                        return Math.max(bars.barWidth, (v / bars.maxVisualizerValue) * bars.maxBarHeight)
                    }
                    height: pointValue
                    topLeftRadius: bars.barWidth / 2
                    topRightRadius: bars.barWidth / 2
                    anchors.bottom: parent.bottom

                    property real intensity: pointValue / bars.maxBarHeight
                    color: Qt.rgba(
                        Appearance.colors.colPrimary.r * intensity + Appearance.colors.colPrimaryContainer.r * (1 - intensity),
                        Appearance.colors.colPrimary.g * intensity + Appearance.colors.colPrimaryContainer.g * (1 - intensity),
                        Appearance.colors.colPrimary.b * intensity + Appearance.colors.colPrimaryContainer.b * (1 - intensity),
                        1
                    )

                    Behavior on height {
                        NumberAnimation { duration: bars.smoothingDuration; easing.type: Easing.OutQuad }
                    }
                }
            }
        }
    }
}
