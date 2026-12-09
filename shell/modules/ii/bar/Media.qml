pragma ComponentBehavior: Bound
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.services
import qs.modules.common.models
import qs
import Qt5Compat.GraphicalEffects
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris

Item {
    id: root
    property color contentColor: Appearance.colors.colOnSecondaryContainer
    property bool contentColorOverridden: false
    signal styleEditorRequested()
    
    property bool vertical: false
    property bool borderless: Config.options.bar.borderless
    property bool isMaterial: Config.options.bar.cornerStyle === 3 || Config.options.bar.cornerStyle === 4
    readonly property MprisPlayer activePlayer: MprisController.activePlayer

    readonly property string cleanedTitle: StringUtils.cleanMusicTitle(activePlayer?.trackTitle) || Translation.tr("No media")

    property var    artUrl:      activePlayer?.trackArtUrl ?? ""
    property string trackTitle:  activePlayer?.trackTitle  ?? ""
    property string trackArtist: activePlayer?.trackArtist ?? ""
    property bool   isPlaying:   activePlayer?.isPlaying   ?? false
    readonly property bool hasPlayer: root.activePlayer !== null
    readonly property real materialTransportWidth: 40
        + (MprisController.canGoPrevious ? 26 + 6 : 0)
        + (MprisController.canGoNext ? 26 + 6 : 0)
    readonly property real materialTextMaxWidth: Math.max(48,
        Config.options.bar.media.maxWidth - 26 - root.materialTransportWidth - 12 - 4)

    function toggleControls() {
        if (!root.hasPlayer)
            return
        if (!GlobalStates.mediaControlsOpen)
            GlobalStates.mediaControlsAnchorItem = root
        GlobalStates.mediaControlsOpen = !GlobalStates.mediaControlsOpen
    }

    property string artDownloadLocation: Directories.coverArt
    property string artFileName:         Qt.md5(artUrl)
    property string artFilePath:         `${artDownloadLocation}/${artFileName}`
    property bool   artDownloaded:       Boolean(root.artUrl && (root.artUrl.startsWith("data:") || root.artUrl.startsWith("file:/") || root.artUrl.startsWith("/")))

    property string displayedArtFilePath: {
        if (!root.artUrl || root.artUrl.length === 0) return ""
        if (root.artUrl.startsWith("data:")) return root.artUrl
        if (root.artUrl.startsWith("file:/")) return root.artUrl
        if (root.artUrl.startsWith("/")) return "file://" + root.artUrl
        if (!root.artDownloaded) return ""
        return Qt.resolvedUrl(artFilePath)
    }

    onArtFilePathChanged: {
        if (!root.artUrl || root.artUrl.length === 0) {
            root.artDownloaded = false
            return
        }
        if (root.artUrl.startsWith("data:") || root.artUrl.startsWith("file:/") || root.artUrl.startsWith("/")) {
            root.artDownloaded = true
            return
        }
        if (root.artUrl.startsWith("http://") || root.artUrl.startsWith("https://")) {
            artDownloader.targetFile  = root.artUrl
            artDownloader.artFilePath = root.artFilePath
            root.artDownloaded = false
            artDownloader.running = true
        } else {
            root.artDownloaded = true
        }
    }

    Process {
        id: artDownloader
        property string targetFile:  root.artUrl
        property string artFilePath: root.artFilePath
        command: ["bash", "-c",
            `[ -f ${artFilePath} ] || curl -sSL '${targetFile}' -o '${artFilePath}'`]
        onExited: { root.artDownloaded = true }
    }

    Layout.fillHeight: true
    implicitWidth: vertical 
        ? Appearance.sizes.verticalBarWidth 
        : (isMaterial 
            ? Math.max(
                Config.options.bar.media.minWidth,
                Math.min(Config.options.bar.media.maxWidth, materialRow.implicitWidth))
            : Math.max(
                Config.options.bar.media.minWidth,
                Math.min(rowLayout.implicitWidth + 8, Config.options.bar.media.maxWidth)
            ))
    implicitHeight: vertical ? (isMaterial ? 32 : mediaCircProg.implicitHeight + 12) : Appearance.sizes.barHeight

    Component.onDestruction: {
        if (GlobalStates.mediaControlsAnchorItem === root)
            GlobalStates.mediaControlsAnchorItem = null
    }

    Timer {
        running: activePlayer?.playbackState == MprisPlaybackState.Playing
        interval: Config.options.resources.updateInterval
        repeat: true
        onTriggered: activePlayer.positionChanged()
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.MiddleButton | Qt.BackButton | Qt.ForwardButton | Qt.RightButton | Qt.LeftButton
        hoverEnabled: !Config.options.bar.tooltips.clickToShow
        onPressed: (event) => {
            if (event.button === Qt.MiddleButton)      MprisController.togglePlaying()
            else if (event.button === Qt.BackButton)   MprisController.previous()
            else if (event.button === Qt.ForwardButton) MprisController.next()
            else if (event.button === Qt.LeftButton && root.hasPlayer) root.toggleControls()
        }
        onClicked: (event) => {
            if (event.button === Qt.RightButton) MprisController.next()
        }
        onPressAndHold: (event) => {
            if (event.button === Qt.RightButton) root.styleEditorRequested()
        }
    }

    // Vertical default
    Loader {
        id: mediaCircProg
        active: root.vertical && !root.isMaterial
        visible: active
        anchors.centerIn: parent
        sourceComponent: ClippedFilledCircularProgress {
            implicitSize: 20
            lineWidth: Appearance.rounding.unsharpen
            value: root.activePlayer?.position / root.activePlayer?.length
            colPrimary: root.contentColor
            enableAnimation: false
            Item {
                anchors.centerIn: parent
                width: 20
                height: 20
                MaterialSymbol {
                    anchors.centerIn: parent
                    fill: 1
                    text: root.activePlayer?.isPlaying ? "pause" : "music_note"
                    iconSize: Appearance.font.pixelSize.normal
                    color: root.contentColor
                }
            }
        }
    }

    // Vertical Material
    Rectangle {
        visible: root.vertical && root.isMaterial
        anchors.centerIn: parent
        color: Appearance.colors.colSecondaryContainer
        radius: Appearance.rounding.full
        implicitWidth: 32
        implicitHeight: 32
        
        MaterialSymbol {
            anchors.centerIn: parent
            fill: 1
            text: root.activePlayer?.isPlaying ? "pause" : "music_note"
            iconSize: Appearance.font.pixelSize.normal
            color: root.contentColor
        }
    }

    // Horizontal default
    Loader {
        id: rowLayout
        active: !root.vertical && !root.isMaterial
        visible: active
        anchors.fill: parent
        sourceComponent: RowLayout {
            spacing: 4
            ClippedFilledCircularProgress {
                Layout.alignment: Qt.AlignVCenter
                Layout.leftMargin: 3
                implicitSize: 20
                lineWidth: Appearance.rounding.unsharpen
                value: root.activePlayer?.position / root.activePlayer?.length
                colPrimary: root.contentColor
                enableAnimation: false
                Item {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    MaterialSymbol {
                        anchors.centerIn: parent
                        fill: 1
                        text: root.activePlayer?.isPlaying ? "pause" : "music_note"
                        iconSize: Appearance.font.pixelSize.normal
                        color: root.contentColor
                    }
                }
            }
            StyledText {
                visible: Config.options.bar.verbose
                Layout.alignment: Qt.AlignVCenter
                Layout.fillWidth: true
                Layout.rightMargin: 0
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                color: root.contentColorOverridden ? root.contentColor : Appearance.colors.colOnLayer1
                text: Config.options.bar.media.onlyTitle ? root.cleanedTitle : `${root.cleanedTitle}${root.activePlayer?.trackArtist ? ' • ' + root.activePlayer.trackArtist : ''}`
            }
        }
    }

    // Horizontal Material
    Loader {
        id: materialRow
        active: !root.vertical && root.isMaterial
        visible: active
        anchors.centerIn: parent
        sourceComponent: RowLayout {
            id: innerRow
            anchors.centerIn: parent
            spacing: 6
            // No MPRIS player: intentional idle state, not a profile fallback.
            Loader {
                active: !root.hasPlayer
                visible: active
                Layout.alignment: Qt.AlignVCenter
                sourceComponent: RowLayout {
                    spacing: 6

                    Rectangle {
                        implicitWidth: 26
                        implicitHeight: 26
                        Layout.alignment: Qt.AlignVCenter
                        Layout.leftMargin: -2
                        radius: Appearance.rounding.full
                        color: Appearance.colors.colSecondaryContainer

                        MaterialSymbol {
                            anchors.centerIn: parent
                            fill: 1
                            text: "music_off"
                            iconSize: Appearance.font.pixelSize.normal
                            color: root.contentColor
                        }
                    }

                    StyledText {
                        Layout.alignment: Qt.AlignVCenter
                        Layout.maximumWidth: root.materialTextMaxWidth
                        text: Translation.tr("No media playing")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: root.contentColor
                        opacity: 0.7
                        elide: Text.ElideRight
                    }
                }
            }

            // Active player: artwork, title, and supported transport controls.
            Loader {
                active: root.hasPlayer
                visible: active
                Layout.alignment: Qt.AlignVCenter
                sourceComponent: RowLayout {
                    spacing: 6

                    Rectangle {
                        id: materialArtRect
                        implicitWidth: 26
                        implicitHeight: 26
                        radius: Appearance.rounding.full
                        color: Appearance.colors.colSecondaryContainer
                        Layout.alignment: Qt.AlignVCenter
                        Layout.leftMargin: -2

                        layer.enabled: root.displayedArtFilePath !== ""
                        layer.effect: OpacityMask {
                            maskSource: Rectangle {
                                width: materialArtRect.width
                                height: materialArtRect.height
                                radius: materialArtRect.radius
                            }
                        }

                        StyledImage {
                            anchors.fill: parent
                            source: root.displayedArtFilePath
                            fillMode: Image.PreserveAspectCrop
                            cache: false
                            antialiasing: true
                            sourceSize.width: materialArtRect.width
                            sourceSize.height: materialArtRect.height
                            visible: root.displayedArtFilePath !== ""
                        }

                        MaterialSymbol {
                            anchors.centerIn: parent
                            fill: 1
                            text: "music_note"
                            iconSize: Appearance.font.pixelSize.normal
                            color: root.contentColor
                            visible: root.displayedArtFilePath === ""
                        }
                    }

                    ColumnLayout {
                        spacing: -4
                        Layout.alignment: Qt.AlignVCenter
                        Layout.topMargin: 2
                        Layout.maximumWidth: root.materialTextMaxWidth

                        StyledText {
                            Layout.maximumWidth: root.materialTextMaxWidth
                            text: root.trackArtist
                            visible: text.length > 0
                            font.pixelSize: Appearance.font.pixelSize.smallest
                            color: root.contentColor
                            opacity: 0.7
                            elide: Text.ElideRight
                        }

                        StyledText {
                            Layout.maximumWidth: root.materialTextMaxWidth
                            text: root.cleanedTitle
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            font.weight: Font.DemiBold
                            color: root.contentColor
                            elide: Text.ElideRight
                        }
                    }

                    RippleButton {
                        implicitWidth: 26
                        implicitHeight: 26
                        buttonRadius: 13
                        visible: MprisController.canGoPrevious
                        colBackground: "transparent"
                        colBackgroundHover: Appearance.colors.colPrimaryContainerHover
                        colRipple: Appearance.colors.colPrimaryContainerActive
                        downAction: () => MprisController.previous()
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            horizontalAlignment: Text.AlignHCenter
                            text: "skip_previous"
                            iconSize: Appearance.font.pixelSize.large
                            fill: 1
                            color: root.contentColor
                        }
                    }

                    RippleButton {
                        implicitWidth: 40
                        implicitHeight: 23
                        enabled: MprisController.canTogglePlaying
                        buttonRadius: root.isPlaying ? Appearance.rounding.normal : 13
                        colBackground: root.isPlaying ? Appearance.colors.colPrimary : Appearance.colors.colSurfaceContainerLow
                        colBackgroundHover: root.isPlaying ? Appearance.colors.colPrimaryHover : Appearance.colors.colPrimaryContainerHover
                        colRipple: root.isPlaying ? Appearance.colors.colPrimaryActive : Appearance.colors.colPrimaryContainerActive
                        downAction: () => MprisController.togglePlaying()
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            horizontalAlignment: Text.AlignHCenter
                            text: root.isPlaying ? "pause" : "play_arrow"
                            iconSize: Appearance.font.pixelSize.large
                            fill: 1
                            color: root.isPlaying ? Appearance.colors.colOnPrimary : Appearance.colors.colOnPrimaryContainer
                        }
                    }

                    RippleButton {
                        implicitWidth: 26
                        implicitHeight: 26
                        buttonRadius: 13
                        visible: MprisController.canGoNext
                        Layout.leftMargin: -4
                        Layout.rightMargin: -2
                        colBackground: "transparent"
                        colBackgroundHover: Appearance.colors.colPrimaryContainerHover
                        colRipple: Appearance.colors.colPrimaryContainerActive
                        downAction: () => MprisController.next()
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            horizontalAlignment: Text.AlignHCenter
                            text: "skip_next"
                            iconSize: Appearance.font.pixelSize.large
                            fill: 1
                            color: root.contentColor
                        }
                    }
                }
            }

        }
    }
}
