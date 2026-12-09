import QtQuick
import QtQuick.Layouts
import qs.modules.common.widgets

StyledText {
    id: root
    Layout.fillWidth: true
    Layout.minimumWidth: 0
    wrapMode: Text.Wrap
    maximumLineCount: 2
    elide: Text.ElideRight

    HoverHandler { id: labelHover }

    StyledToolTip {
        extraVisibleCondition: false
        alternativeVisibleCondition: labelHover.hovered && root.truncated
        text: root.text
    }
}
