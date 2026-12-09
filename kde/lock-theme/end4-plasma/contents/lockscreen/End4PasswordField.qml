// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import org.kde.plasma.extras as PlasmaExtras
import org.kde.kirigami as Kirigami

// Keep KDE's password control, actions, echo policy and all submit handling.
// Replace only its paint: one capsule for neutral, focused and error states.
PlasmaExtras.PasswordField {
    id: field
    property bool showError: false
    color: End4Tokens.readable(End4Tokens.onSurface, End4Tokens.field, 1)
    placeholderTextColor: End4Tokens.readable(End4Tokens.onSurfaceVariant, End4Tokens.field, 1)
    background: Rectangle {
        // Plasma's TextField uses these margins for text and action padding.
        readonly property QtObject margins: QtObject {
            readonly property real left: Kirigami.Units.largeSpacing * 1.5
            readonly property real right: left
            readonly property real top: Kirigami.Units.smallSpacing
            readonly property real bottom: top
        }
        implicitHeight: Kirigami.Units.gridUnit * 1.9
        radius: height / 2
        color: End4Tokens.field
        border.width: field.showError || field.activeFocus ? 2 : 1
        border.color: field.showError ? End4Tokens.readable(End4Tokens.error, color, 1)
                    : field.activeFocus ? End4Tokens.readable(End4Tokens.focusRing, color, 1)
                    : End4Tokens.outline
    }
}
