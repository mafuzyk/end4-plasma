/*
    SPDX-FileCopyrightText: end4 contributors

    SPDX-License-Identifier: GPL-3.0-or-later

    end4 media segment for the left island. Live MPRIS only
    (org.kde.plasma.private.mpris MultiplexerModel, stock role
    names and container actions). Shown only when a real player
    exposes a track; no player or an empty track hides the segment
    entirely (identity mode shows instead). Transport buttons are
    pointer-only (Qt.NoFocus, owner-mandated divergence from stock,
    spec section 6); system media keys still reach the player.
*/

import QtQuick
import QtQuick.Layouts

import org.kde.plasma.components as PlasmaComponents3
import org.kde.kirigami as Kirigami
import org.kde.plasma.private.mpris as Mpris

Item {
    id: root
    objectName: "end4Media"

    // True only for a real player with a non-empty track title.
    readonly property bool hasTrack: !!instantiator.currentRow && instantiator.currentRow.activeTrack
    // Preserve the title and play/pause; drop secondary controls first.
    readonly property bool narrow: Screen.width > 0 && Screen.width < End4Tokens.narrowWidth

    implicitWidth: hasTrack ? (narrow ? Kirigami.Units.gridUnit * 14 : Kirigami.Units.gridUnit * 17) : 0
    implicitHeight: hasTrack ? End4Tokens.controlSize : 0
    visible: hasTrack

    Repeater {
        id: instantiator
        property Item currentRow: null
        onItemAdded: (index, item) => { if (index === 0) currentRow = item }
        onItemRemoved: (index, item) => { if (currentRow === item) currentRow = null }
        model: Mpris.MultiplexerModel { }

        RowLayout {
            id: controlsRow
            anchors.fill: parent
            spacing: Kirigami.Units.smallSpacing
            visible: index === 0

            property string trackTitle: model.track
            property bool playing: model.playbackStatus === Mpris.PlaybackStatus.Playing
            readonly property bool activeTrack: model.playbackStatus !== Mpris.PlaybackStatus.Stopped
                                                && trackTitle.length > 0

            End4RoundArt {
                objectName: "end4RoundArt"
                Layout.preferredWidth: End4Tokens.controlSize
                Layout.preferredHeight: Layout.preferredWidth
                Layout.alignment: Qt.AlignVCenter
                visible: root.width >= Kirigami.Units.gridUnit * 7
                fallbackIcon: "media-album-track"
                // Only display local artwork in the lock process.
                source: model.artUrl && model.artUrl.toString().startsWith("file:///") ? model.artUrl : ""
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 0

                PlasmaComponents3.Label {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    Layout.minimumHeight: 0
                    Layout.preferredHeight: Math.floor(End4Tokens.controlSize * 0.48)
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(End4Tokens.controlSize * 0.40)
                    font.weight: 600
                    maximumLineCount: 1
                    text: model.track
                    textFormat: Text.PlainText
                    wrapMode: Text.NoWrap
                    color: End4Tokens.islandInk
                }

                PlasmaComponents3.Label {
                    Layout.minimumHeight: 0
                    Layout.preferredHeight: Math.floor(End4Tokens.controlSize * 0.38)
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(End4Tokens.controlSize * 0.34)
                    color: End4Tokens.islandSecondaryInk
                    Layout.fillWidth: true
                    wrapMode: Text.NoWrap
                    elide: Text.ElideRight
                    text: model.artist || model.identity
                    textFormat: Text.PlainText
                    maximumLineCount: 1
                    visible: text.length > 0
                }

                // Read-only progress (no seek on lock, spec section 10).
                Rectangle {
                    Layout.fillWidth: true
                    Layout.topMargin: 1
                    implicitHeight: 2
                    radius: 2
                    color: Qt.rgba(End4Tokens.onSurfaceVariant.r, End4Tokens.onSurfaceVariant.g,
                                   End4Tokens.onSurfaceVariant.b, 0.35)
                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        radius: 2
                        width: parent.width * progressFraction
                        color: End4Tokens.primary
                        readonly property real progressFraction: model.length > 0
                            ? Math.min(1, Math.max(0, model.position / model.length)) : 0
                    }
                }
            }

            End4PillButton {
                Layout.preferredHeight: End4Tokens.controlSize
                Layout.preferredWidth: Layout.preferredHeight
                Layout.alignment: Qt.AlignVCenter
                visible: root.width >= Kirigami.Units.gridUnit * 11
                         && (model.canGoPrevious || model.canGoNext)
                enabled: model.canGoPrevious
                focusPolicy: Qt.NoFocus
                icon.name: LayoutMirroring.enabled ? "media-skip-forward" : "media-skip-backward"
                onClicked: model.container.Previous()
                Accessible.name: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button Accessible only", "Previous track")
            }

            End4PillButton {
                Layout.preferredHeight: End4Tokens.controlSize
                Layout.preferredWidth: Layout.preferredHeight
                Layout.alignment: Qt.AlignVCenter
                focusPolicy: Qt.NoFocus
                objectName: "end4PlayPause"
                emphasized: true
                enabled: model.canControl && (controlsRow.playing ? model.canPause : model.canPlay)
                icon.name: controlsRow.playing ? "media-playback-pause" : "media-playback-start"
                onClicked: model.container.PlayPause()
                Accessible.name: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button Accessible only", "Play or Pause media")
            }

            End4PillButton {
                Layout.preferredHeight: End4Tokens.controlSize
                Layout.preferredWidth: Layout.preferredHeight
                Layout.alignment: Qt.AlignVCenter
                visible: root.width >= Kirigami.Units.gridUnit * 11
                         && (model.canGoPrevious || model.canGoNext)
                enabled: model.canGoNext
                focusPolicy: Qt.NoFocus
                icon.name: LayoutMirroring.enabled ? "media-skip-backward" : "media-skip-forward"
                Accessible.name: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button Accessible only", "Next track")
                onClicked: model.container.Next()
            }
        }
    }
}
