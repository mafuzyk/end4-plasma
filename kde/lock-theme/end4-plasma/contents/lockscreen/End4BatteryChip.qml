/*
    SPDX-FileCopyrightText: end4 contributors

    SPDX-License-Identifier: GPL-3.0-or-later

    Battery pair for the right island, from the same live battery
    model the stock greeter Battery component reads. Hidden when
    the machine has no internal battery. Low and not charging
    paints the chip face errorContainer (spec section 5); the
    percent text stays present (never color alone).
*/

import QtQuick
import QtQuick.Layouts

import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.workspace.components as PW
import org.kde.kirigami as Kirigami
import org.kde.plasma.private.battery

Rectangle {
    id: root

    property bool hasBattery: batteryControl.hasInternalBatteries
    readonly property bool isLow: hasBattery && !batteryControl.pluggedIn
                                  && batteryControl.percent <= 20

    implicitWidth: chipRow.implicitWidth + Kirigami.Units.largeSpacing
    implicitHeight: chipRow.implicitHeight + Kirigami.Units.smallSpacing
    visible: hasBattery
    radius: height / 2
    color: isLow ? End4Tokens.errorContainer : "transparent"

    BatteryControlModel {
        id: batteryControl
    }

    RowLayout {
        id: chipRow
        anchors.centerIn: parent
        spacing: Kirigami.Units.smallSpacing

        PW.BatteryIcon {
            Layout.preferredHeight: Kirigami.Units.iconSizes.medium
            Layout.preferredWidth: Layout.preferredHeight
            Layout.alignment: Qt.AlignVCenter
            pluggedIn: batteryControl.pluggedIn
            hasBattery: batteryControl.hasCumulative
            percent: batteryControl.percent
        }

        PlasmaComponents3.Label {
            Layout.alignment: Qt.AlignVCenter
            text: Math.round(batteryControl.percent) + "%"
            textFormat: Text.PlainText
            color: root.isLow ? End4Tokens.onErrorContainer : End4Tokens.onSurface
            font.features: { "tnum": 1 }
            Accessible.name: i18nd("plasma_lookandfeel_org.kde.lookandfeel", "Battery at %1%", Math.round(batteryControl.percent))
        }
    }
}
