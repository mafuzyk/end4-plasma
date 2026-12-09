/* SPDX-FileCopyrightText: end4 contributors SPDX-License-Identifier: GPL-3.0-or-later */

import QtQuick
import QtQuick.Layouts

import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.workspace.components as PW
import org.kde.kirigami as Kirigami

Item {
    id: chipRoot
    property bool narrow: false
    readonly property bool hasLayout: switcher.layoutNames.shortName.length > 0

    implicitWidth: hasLayout ? chipRow.implicitWidth : 0
    implicitHeight: hasLayout ? chipRow.implicitHeight : 0
    visible: hasLayout

    RowLayout {
        id: chipRow
        anchors.fill: parent
        spacing: Kirigami.Units.smallSpacing

        Kirigami.Icon {
            Layout.preferredWidth: Kirigami.Units.iconSizes.smallMedium
            Layout.preferredHeight: Layout.preferredWidth
            Layout.alignment: Qt.AlignVCenter
            source: "input-keyboard"
            visible: !chipRoot.narrow
        }

        PlasmaComponents3.Label {
            Layout.alignment: Qt.AlignVCenter
            text: switcher.layoutNames.shortName
            textFormat: Text.PlainText
            color: End4Tokens.onSurfaceVariant
            font.pixelSize: (Kirigami.Units.fontSize * 0.92) | 0
            Accessible.name: switcher.layoutNames.longName
        }
    }

    PW.KeyboardLayoutSwitcher {
        id: switcher
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton
    }
}
