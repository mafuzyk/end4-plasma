pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Wayland
import Quickshell.Hyprland

Scope {
    id: root
    property bool visible: false
    readonly property MprisPlayer activePlayer: MprisController.activePlayer
    readonly property var realPlayers: MprisController.players
    readonly property var meaningfulPlayers: {
        const preferred = Config.options.bar.media.preferredPlayer.trim().toLowerCase()
        if (preferred.length === 0) return filterDuplicatePlayers(realPlayers)
        const filtered = realPlayers.filter(p =>
            (p.identity ?? "").toLowerCase().includes(preferred) ||
            (p.desktopEntry ?? "").toLowerCase().includes(preferred)
        )
        if (filtered.length === 0) return filterDuplicatePlayers(realPlayers)
        return filterDuplicatePlayers(filtered)
    }
    readonly property real osdWidth: Appearance.sizes.osdWidth
    readonly property real widgetWidth: Appearance.sizes.mediaControlsWidth
    readonly property real widgetHeight: Appearance.sizes.mediaControlsHeight
    property real popupRounding: Appearance.rounding.screenRounding - Appearance.sizes.hyprlandGapsOut + 1

    readonly property string mediaPosition: {
        if (Config.options.bar.layouts.leftLayout.includes("media")) return "left"
        if (Config.options.bar.layouts.middleLayout.includes("media")) return "center"
        if (Config.options.bar.layouts.rightLayout.includes("media")) return "right"
        return "center"
    }

    readonly property bool barVertical: Config.options.bar.vertical
    readonly property string growFrom: {
        if (barEdge === "bottom") return "bottom"
        if (barEdge === "top") return "top"
        if (mediaPosition === "left") return "top"
        if (mediaPosition === "right") return "bottom"
        return "center"
    }
    readonly property string barEdge: {
        if (!barVertical) return Config.options.bar.bottom ? "bottom" : "top"
        return Config.options.bar.bottom ? "right" : "left"
    }
    readonly property real barThickness: barVertical ? Appearance.sizes.verticalBarWidth : Appearance.sizes.barHeight

    // The media widget records itself before opening the popup, so the surface
    // can be placed next to the clicked item. IPC/global-shortcut opens leave
    // this null and keep the bar-edge fallback below.
    readonly property var anchorItem: GlobalStates.mediaControlsAnchorItem
    readonly property var anchorWindow: root.anchorItem?.QsWindow?.window ?? null
    readonly property var anchorScreen: {
        if (!root.anchorWindow || !root.anchorWindow.screen)
            return null;
        return Quickshell.screens.find(screen => screen.name === root.anchorWindow.screen.name) ?? null;
    }

    function filterDuplicatePlayers(players) {
        let filtered = [];
        let used = new Set();

        for (let i = 0; i < players.length; ++i) {
            if (used.has(i))
                continue;
            let p1 = players[i];
            let group = [i];

            // Find duplicates by trackTitle prefix
            for (let j = i + 1; j < players.length; ++j) {
                let p2 = players[j];
                if (p1.trackTitle && p2.trackTitle && (p1.trackTitle.includes(p2.trackTitle) || p2.trackTitle.includes(p1.trackTitle)) || (Math.abs(p1.position - p2.position) <= 2 && Math.abs(p1.length - p2.length) <= 2)) {
                    group.push(j);
                }
            }

            // Pick the one with non-empty trackArtUrl, or fallback to the first
            let chosenIdx = group.find(idx => players[idx].trackArtUrl && players[idx].trackArtUrl.length > 0);
            if (chosenIdx === undefined)
                chosenIdx = group[0];

            filtered.push(players[chosenIdx]);
            group.forEach(idx => used.add(idx));
        }
        return filtered;
    }

    Connections {
        target: GlobalStates
        function onMediaControlsOpenChanged() {
            if (!GlobalStates.mediaControlsOpen)
                GlobalStates.mediaControlsAnchorItem = null;
        }
    }

    Loader {
        id: mediaControlsLoader
        active: GlobalStates.mediaControlsOpen
        onActiveChanged: {
            if (!mediaControlsLoader.active && root.realPlayers.length === 0) {
                GlobalStates.mediaControlsOpen = false;
            }
        }

        sourceComponent: PanelWindow {
            id: panelWindow
            visible: true

            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0
            implicitWidth: root.widgetWidth
            implicitHeight: playerColumnLayout.implicitHeight
            color: "transparent"
            WlrLayershell.namespace: "quickshell:mediaControls"
            screen: root.anchorScreen

            anchors {
                top: panelWindow.anchorBarEdge !== "bottom"
                bottom: panelWindow.anchorBarEdge === "bottom"
                left: panelWindow.anchorBarEdge !== "right"
                right: panelWindow.anchorBarEdge === "right"
            }
            readonly property real cardMargin: Appearance.sizes.elevationMargin
            readonly property real inset: Config.options.hyprland.general.gapsOut
            readonly property var targetScreen: panelWindow.screen ?? Quickshell.screens[0] ?? null
            readonly property real screenWidth: targetScreen?.width ?? 0
            readonly property real screenHeight: targetScreen?.height ?? 0
            readonly property var reserved: {
                const bar = root.barThickness
                const barReserved = [root.barEdge === "left" ? bar : 0, root.barEdge === "top" ? bar : 0, root.barEdge === "right" ? bar : 0, root.barEdge === "bottom" ? bar : 0]
                const monitor = HyprlandData.monitors.find(m => m.name === panelWindow.screen?.name)
                if (monitor?.reserved)
                    return monitor.reserved.map((value, index) => Math.max(value ?? 0, barReserved[index]))
                return barReserved
            }

            // Layer-shell windows have no reliable global origin on Wayland.
            // Derive the bar/trigger position from the anchor window's
            // layer-shell anchors and margins, then add the item-local point.
            // Same approach as SysTrayMenuOverlay.
            readonly property point barOrigin: {
                const win = root.anchorWindow
                if (!win)
                    return Qt.point(0, 0)
                const a = win.anchors
                const m = win.margins
                let ox = 0
                if (a && a.left)
                    ox = m ? (m.left ?? 0) : 0
                else if (a && a.right)
                    ox = panelWindow.screenWidth - win.width - (m ? (m.right ?? 0) : 0)
                else
                    ox = (panelWindow.screenWidth - win.width) / 2

                let oy = 0
                if (a && a.top)
                    oy = m ? (m.top ?? 0) : 0
                else if (a && a.bottom)
                    oy = panelWindow.screenHeight - win.height - (m ? (m.bottom ?? 0) : 0)
                else
                    oy = (panelWindow.screenHeight - win.height) / 2

                return Qt.point(ox, oy)
            }
            readonly property rect barRect: {
                const win = root.anchorWindow
                if (!win)
                    return Qt.rect(0, 0, 0, 0)
                return Qt.rect(panelWindow.barOrigin.x, panelWindow.barOrigin.y, win.width, win.height)
            }
            readonly property rect triggerRect: {
                const item = root.anchorItem
                if (!item)
                    return Qt.rect(0, 0, 0, 0)
                const localPos = item.mapToItem(null, 0, 0)
                return Qt.rect(
                    panelWindow.barOrigin.x + localPos.x,
                    panelWindow.barOrigin.y + localPos.y,
                    item.width,
                    item.height
                )
            }
            readonly property string anchorBarEdge: {
                const win = root.anchorWindow
                if (win && win.width > 0 && win.height > 0) {
                    const a = win.anchors
                    if (win.width >= win.height)
                        return (a && a.bottom) ? "bottom" : "top"
                    return (a && a.right) ? "right" : "left"
                }
                return root.barEdge
            }
            readonly property real cardWidth: root.widgetWidth - cardMargin * 2
            readonly property real cardHeight: Math.max(0, playerColumnLayout.implicitHeight - cardMargin * 2)
            readonly property point anchoredCardPos: {
                const gap = Math.max(0, panelWindow.inset)
                const bar = panelWindow.barRect
                const trig = panelWindow.triggerRect
                let x = 0
                let y = 0
                switch (panelWindow.anchorBarEdge) {
                case "bottom":
                    x = trig.x + trig.width / 2 - panelWindow.cardWidth / 2
                    y = bar.y - gap - panelWindow.cardHeight
                    break
                case "left":
                    x = bar.x + bar.width + gap
                    y = trig.y + trig.height / 2 - panelWindow.cardHeight / 2
                    break
                case "right":
                    x = bar.x - gap - panelWindow.cardWidth
                    y = trig.y + trig.height / 2 - panelWindow.cardHeight / 2
                    break
                default: // top
                    x = trig.x + trig.width / 2 - panelWindow.cardWidth / 2
                    y = bar.y + bar.height + gap
                    break
                }
                const minX = panelWindow.inset
                const maxX = Math.max(minX, panelWindow.screenWidth - panelWindow.inset - panelWindow.cardWidth)
                const minY = panelWindow.inset
                const maxY = Math.max(minY, panelWindow.screenHeight - panelWindow.inset - panelWindow.cardHeight)
                return Qt.point(
                    Math.max(minX, Math.min(x, maxX)),
                    Math.max(minY, Math.min(y, maxY))
                )
            }
            readonly property real fallbackCardX: {
                const minX = panelWindow.reserved[0] + panelWindow.inset
                const maxX = panelWindow.screenWidth - panelWindow.reserved[2] - panelWindow.inset - panelWindow.cardWidth
                if (panelWindow.anchorBarEdge === "left") return minX
                if (panelWindow.anchorBarEdge === "right") return maxX
                if (root.mediaPosition === "left") return minX
                if (root.mediaPosition === "right") return maxX
                return (minX + maxX) / 2
            }
            readonly property real fallbackCardY: {
                const minY = panelWindow.reserved[1] + panelWindow.inset
                const maxY = panelWindow.screenHeight - panelWindow.reserved[3] - panelWindow.inset - panelWindow.cardHeight
                if (panelWindow.anchorBarEdge === "top") return minY
                if (panelWindow.anchorBarEdge === "bottom") return maxY
                if (root.mediaPosition === "left") return minY
                if (root.mediaPosition === "right") return maxY
                return (minY + maxY) / 2
            }
            readonly property point cardPos: root.anchorItem
                ? panelWindow.anchoredCardPos
                : Qt.point(panelWindow.fallbackCardX, panelWindow.fallbackCardY)

            // Anchor the edge that faces the bar so later height changes grow
            // away from it instead of sliding the card back under the bar.
            margins {
                top: panelWindow.anchorBarEdge === "bottom" ? 0 : panelWindow.cardPos.y - panelWindow.cardMargin
                bottom: panelWindow.anchorBarEdge === "bottom"
                    ? panelWindow.screenHeight - panelWindow.cardPos.y - panelWindow.cardHeight - panelWindow.cardMargin
                    : 0
                left: panelWindow.anchorBarEdge === "right" ? 0 : panelWindow.cardPos.x - panelWindow.cardMargin
                right: panelWindow.anchorBarEdge === "right"
                    ? panelWindow.screenWidth - panelWindow.cardPos.x - panelWindow.cardWidth - panelWindow.cardMargin
                    : 0
            }

            mask: Region {
                item: root.meaningfulPlayers.length === 1 && playerColumnLayout.firstCard ? playerColumnLayout.firstCard : playerColumnLayout
            }

            Component.onCompleted: {
                HyprlandData.updateMonitors()
                if (!Config.options.bar.media.alwaysVisible)
                    GlobalFocusGrab.addDismissable(panelWindow);
            }
            Component.onDestruction: {
                if (!Config.options.bar.media.alwaysVisible)
                    GlobalFocusGrab.removeDismissable(panelWindow);
            }
            Connections {
                target: GlobalFocusGrab
                function onDismissed() {
                    if (!Config.options.bar.media.alwaysVisible)
                        GlobalStates.mediaControlsOpen = false;
                }
            }

            ColumnLayout {
                id: playerColumnLayout
                property Item firstCard: null
                anchors.fill: parent
                spacing: -Appearance.sizes.elevationMargin // Shadow overlap okay

                Repeater {
                    id: playersRepeater
                    onItemAdded: playerColumnLayout.firstCard = playersRepeater.itemAt(0)?.cardItem ?? null
                    onItemRemoved: playerColumnLayout.firstCard = playersRepeater.itemAt(0)?.cardItem ?? null
                    model: ScriptModel {
                        values: root.meaningfulPlayers
                    }
                    delegate: Player {
                        id: playerDelegate
                        required property MprisPlayer modelData
                        readonly property real targetHeight: showLyrics ? 290 : Appearance.sizes.mediaControlsHeight
                        player: modelData
                        visualizerPoints: GlobalStates.visualizerPoints  
                        implicitWidth: root.widgetWidth
                        implicitHeight: root.meaningfulPlayers.length === 1 ? 290 : targetHeight
                        designHeight: targetHeight
                        radius: root.popupRounding
                        animateResize: true
                        growFrom: root.growFrom
                    }
                }

                Item {
                    // No player placeholder
                    Layout.alignment: {
                        if (panelWindow.anchors.left)
                            return Qt.AlignLeft;
                        if (panelWindow.anchors.right)
                            return Qt.AlignRight;
                        return Qt.AlignHCenter;
                    }
                    Layout.leftMargin: Appearance.sizes.hyprlandGapsOut
                    Layout.rightMargin: Appearance.sizes.hyprlandGapsOut
                    visible: root.meaningfulPlayers.length === 0
                    implicitWidth: placeholderBackground.implicitWidth + Appearance.sizes.elevationMargin
                    implicitHeight: placeholderBackground.implicitHeight + Appearance.sizes.elevationMargin

                    StyledRectangularShadow {
                        target: placeholderBackground
                    }

                    Rectangle {
                        id: placeholderBackground
                        anchors.centerIn: parent
                        color: Appearance.colors.colLayer0
                        radius: root.popupRounding
                        property real padding: 20
                        implicitWidth: placeholderLayout.implicitWidth + padding * 2
                        implicitHeight: placeholderLayout.implicitHeight + padding * 2

                        ColumnLayout {
                            id: placeholderLayout
                            anchors.centerIn: parent
                            spacing: 6

                            MaterialSymbol {
                                Layout.alignment: Qt.AlignHCenter
                                text: "music_off"
                                iconSize: 36
                                fill: 1
                                color: Appearance.colors.colSubtext
                            }
                            StyledText {
                                Layout.alignment: Qt.AlignHCenter
                                horizontalAlignment: Text.AlignHCenter
                                text: Translation.tr("Nothing playing")
                                font.pixelSize: Appearance.font.pixelSize.large
                            }
                            StyledText {
                                Layout.alignment: Qt.AlignHCenter
                                horizontalAlignment: Text.AlignHCenter
                                color: Appearance.colors.colSubtext
                                text: Translation.tr("Start playback in an app that supports MPRIS")
                                font.pixelSize: Appearance.font.pixelSize.small
                            }
                        }
                    }
                }
            }
        }
    }

    IpcHandler {
        target: "mediaControls"

        function toggle(): void {
            GlobalStates.mediaControlsOpen = !GlobalStates.mediaControlsOpen;
            if (GlobalStates.mediaControlsOpen)
                Notifications.timeoutAll();
        }

        function close(): void {
            GlobalStates.mediaControlsOpen = false;
        }

        function open(): void {
            GlobalStates.mediaControlsOpen = true;
            Notifications.timeoutAll();
        }
    }

    CompositorGlobalShortcut {
        name: "mediaControlsToggle"
        description: "Toggles media controls on press"

        onPressed: {
            GlobalStates.mediaControlsOpen = !GlobalStates.mediaControlsOpen;
        }
    }
    CompositorGlobalShortcut {
        name: "mediaControlsOpen"
        description: "Opens media controls on press"

        onPressed: {
            GlobalStates.mediaControlsOpen = true;
        }
    }
    CompositorGlobalShortcut {
        name: "mediaControlsClose"
        description: "Closes media controls on press"

        onPressed: {
            GlobalStates.mediaControlsOpen = false;
        }
    }
}
