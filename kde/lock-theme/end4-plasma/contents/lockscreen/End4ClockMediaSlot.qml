/*
    SPDX-FileCopyrightText: end4 contributors

    SPDX-License-Identifier: GPL-3.0-or-later

    Clock/media slot seam. Loaded by the stock MainBlock media Loader
    in LockScreenUi.qml in place of MediaControls.qml directly.

    This spike forwards unchanged to the stock MediaControls.qml
    (MPRIS multiplexer model). The themed pass replaces the Loader
    source below with end4 clock + media widgets; the slot's size
    contract (fill width, height = implicitHeight of the child) is
    what MainBlock already expects, and width collapses to 0 height
    when config.showMediaControls is false and nothing is loaded.
*/

import QtQuick

Item {
    implicitWidth: mediaLoader.item ? mediaLoader.item.implicitWidth : 0
    implicitHeight: mediaLoader.item ? mediaLoader.item.implicitHeight : 0

    Loader {
        id: mediaLoader
        anchors.fill: parent
        source: "MediaControls.qml"
    }
}
