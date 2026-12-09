/*
    SPDX-FileCopyrightText: end4 contributors

    SPDX-License-Identifier: GPL-3.0-or-later

    Single auxiliary slot (spec 2.2 arbitration), bottom-right.
    Exactly one face at a time, chosen here in one place:
    media (live player, handled by the wrapper suppressing this
    slot) > countdown (real running timer) > weather (fresh
    snapshot) > resources (fresh snapshot). Empty or stale data
    hides the card; nothing is fabricated. Snapshot fields are
    validated (weather needs temp+condition, resources needs at
    least one percentage, timer needs a future end time).
*/

import QtQuick
import QtQuick.Layouts

import org.kde.plasma.components as PlasmaComponents3
import org.kde.kirigami as Kirigami

Rectangle {
    id: root

    // Media wins in the left island; the wrapper passes this in.
    property bool hasMedia: false
    // Narrow/short screens hide the aux card first (spec 4.4).
    property bool suppressForSize: false

    property int nowSec: Math.floor(Date.now() / 1000)

    readonly property var weather: End4Palette.weather
    readonly property var resources: End4Palette.resources
    readonly property var timerData: End4Palette.timerData

    readonly property bool weatherValid: weather !== null
        && weather.tempC !== undefined && weather.tempC !== null
        && weather.condition !== undefined && weather.condition.length > 0
    readonly property bool resourcesValid: resources !== null
        && (resources.cpuPct !== undefined && resources.cpuPct !== null
            || resources.memPct !== undefined && resources.memPct !== null
            || resources.batteryPct !== undefined && resources.batteryPct !== null
            || resources.diskPct !== undefined && resources.diskPct !== null)
    readonly property bool timerValid: timerData !== null
        && timerData.endsAtEpochSec !== undefined
        && timerData.endsAtEpochSec > nowSec

    readonly property string auxKind: (hasMedia || suppressForSize) ? "" : (timerValid ? "countdown" : (weatherValid ? "weather" : (resourcesValid ? "resources" : "")))

    implicitWidth: Math.max(Kirigami.Units.gridUnit * 5,
                            Math.min(Kirigami.Units.gridUnit * 14, auxLoader.item ? auxLoader.item.implicitWidth : 0))
                   + Kirigami.Units.largeSpacing * 2
    implicitHeight: auxLoader.implicitHeight + Kirigami.Units.largeSpacing * 2
    visible: auxKind !== ""
    radius: End4Tokens.auxRadius
    color: Qt.rgba(End4Tokens.card.r, End4Tokens.card.g, End4Tokens.card.b, End4Tokens.cardAlpha)
    border.width: 1
    border.color: Qt.rgba(End4Tokens.borderOnGlass.r, End4Tokens.borderOnGlass.g,
                          End4Tokens.borderOnGlass.b, End4Tokens.borderOnGlassAlpha)

    Timer {
        interval: 1000
        running: root.visible
        repeat: true
        onTriggered: root.nowSec = Math.floor(Date.now() / 1000)
    }

    Loader {
        id: auxLoader
        anchors.fill: parent
        anchors.margins: Kirigami.Units.largeSpacing
        sourceComponent: root.auxKind === "countdown" ? countdownFace
            : root.auxKind === "weather" ? weatherFace
            : root.auxKind === "resources" ? resourcesFace : null
    }

    Component {
        id: weatherFace
        RowLayout {
            spacing: Kirigami.Units.largeSpacing
            Kirigami.Icon {
                Layout.preferredWidth: Kirigami.Units.iconSizes.medium
                Layout.preferredHeight: Layout.preferredWidth
                Layout.alignment: Qt.AlignVCenter
                source: root.weather.icon
                visible: root.weather.icon && root.weather.icon.length > 0
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 0
                PlasmaComponents3.Label {
                    text: Math.round(root.weather.tempC) + "°"
                    textFormat: Text.PlainText
                    color: End4Tokens.cardInk
                    font.pixelSize: (Kirigami.Units.fontSize * 1.9) | 0
                    font.features: { "tnum": 1 }
                }
                PlasmaComponents3.Label {
                    Layout.fillWidth: true
                    text: root.weather.condition
                    textFormat: Text.PlainText
                    color: End4Tokens.cardSecondaryInk
                    font.pixelSize: (Kirigami.Units.fontSize * 0.95) | 0
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }
        }
    }

    Component {
        id: countdownFace
        ColumnLayout {
            anchors.centerIn: parent
            spacing: 0
            PlasmaComponents3.Label {
                text: {
                    var remain = Math.max(0, root.timerData.endsAtEpochSec - root.nowSec);
                    var mm = Math.floor(remain / 60);
                    var ss = remain % 60;
                    return (mm < 10 ? "0" : "") + mm + ":" + (ss < 10 ? "0" : "") + ss;
                }
                textFormat: Text.PlainText
                color: End4Tokens.cardInk
                font.pixelSize: (Kirigami.Units.fontSize * 1.9) | 0
                font.features: { "tnum": 1 }
            }
            PlasmaComponents3.Label {
                text: root.timerData.label && root.timerData.label.length > 0 ? root.timerData.label : ""
                textFormat: Text.PlainText
                color: End4Tokens.cardSecondaryInk
                font.pixelSize: (Kirigami.Units.fontSize * 0.95) | 0
                visible: text.length > 0
            }
        }
    }

    Component {
        id: resourcesFace
        ColumnLayout {
            anchors.centerIn: parent
            spacing: Kirigami.Units.smallSpacing / 2
            function row(label, value) {
                return { "label": label, "value": value };
            }
            Repeater {
                model: [
                    { "label": i18ndc("plasma_shell_org.kde.plasma.desktop", "@info", "CPU"), "value": root.resources.cpuPct },
                    { "label": i18ndc("plasma_shell_org.kde.plasma.desktop", "@info", "Memory"), "value": root.resources.memPct },
                    { "label": i18ndc("plasma_shell_org.kde.plasma.desktop", "@info", "Battery"), "value": root.resources.batteryPct },
                    { "label": i18ndc("plasma_shell_org.kde.plasma.desktop", "@info", "Disk"), "value": root.resources.diskPct }
                ]
                delegate: RowLayout {
                    required property var modelData
                    visible: modelData.value !== undefined && modelData.value !== null
                    PlasmaComponents3.Label {
                        Layout.fillWidth: true
                        text: modelData.label
                        textFormat: Text.PlainText
                        color: End4Tokens.cardSecondaryInk
                        font.pixelSize: (Kirigami.Units.fontSize * 0.9) | 0
                    }
                    PlasmaComponents3.Label {
                        text: Math.round(modelData.value) + "%"
                        textFormat: Text.PlainText
                        color: End4Tokens.cardInk
                        font.features: { "tnum": 1 }
                        Accessible.name: modelData.label + " " + Math.round(modelData.value) + "%"
                    }
                }
            }
        }
    }
}
