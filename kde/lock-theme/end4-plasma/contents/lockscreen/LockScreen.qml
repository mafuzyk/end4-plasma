/*
    SPDX-FileCopyrightText: 2014 Aleix Pol Gonzalez <aleixpol@blue-systems.com>

    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick

Item {
    id: root
    property bool debug: false
    property string notification
    signal clearPassword()
    signal notificationRepeated()

    // These are magical properties that kscreenlocker looks for
    property bool viewVisible: false

    LayoutMirroring.enabled: Application.layoutDirection === Qt.RightToLeft
    LayoutMirroring.childrenInherit: true

    implicitWidth: 800
    implicitHeight: 600

    // end4 spike: greeter log marker proving this package (not the
    // bundled fallback theme) was loaded. Invisible; safe to keep.
    Component.onCompleted: {
        console.log("end4-plasma lockscreen theme loaded")
        console.log("end4-plasma authenticator context present, types:", authenticator.authenticatorTypes)
    }

    LockScreenUi {
        anchors.fill: parent
    }
}
