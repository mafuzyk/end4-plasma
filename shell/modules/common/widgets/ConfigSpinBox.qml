import qs.modules.common.widgets
import qs.modules.common
import QtQuick
import QtQuick.Layouts

GridLayout {
    id: root
    property string text: ""
    property string icon
    property alias value: spinBoxWidget.value
    property alias stepSize: spinBoxWidget.stepSize
    property alias from: spinBoxWidget.from
    property alias to: spinBoxWidget.to
    signal valueModified()
    columns: width < spinBoxWidget.implicitWidth + 106 ? 1 : 2
    rowSpacing: 6
    columnSpacing: 10
    Layout.leftMargin: 8
    Layout.rightMargin: 8

    RowLayout {
        Layout.fillWidth: true
        spacing: 10
        OptionalMaterialSymbol {
            icon: root.icon
            opacity: root.enabled ? 1 : 0.4
        }
        ConfigFormLabel {
            id: labelWidget
            text: root.text
            color: Appearance.colors.colOnSecondaryContainer
            opacity: root.enabled ? 1 : 0.4
        }
    }

    StyledSpinBox {
        id: spinBoxWidget
        Layout.fillWidth: false
        Layout.alignment: Qt.AlignRight
        value: root.value
        onValueModified: root.valueModified()
    }
}
