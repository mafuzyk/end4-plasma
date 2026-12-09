import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.services
import QtQuick
import QtQuick.Layouts

/**
 * Bar screen selector. The monitor list comes from the active compositor
 * backend (MonitorSelection) rather than Hyprland directly, so it also works
 * on KWin with several outputs and keeps saved names of disconnected screens.
 */
ColumnLayout {
    id: root
    objectName: "barMonitorSelector"
    required property var configEntry
    Layout.fillWidth: true
    spacing: 2

    readonly property var monitorNames: MonitorSelection.namesFor(root.configEntry.screenList)

    Rectangle {
        id: allRow
        Layout.fillWidth: true
        implicitHeight: allSwitchItem.implicitHeight + 16 + 8
        color: Appearance.colors.colLayer1
        topLeftRadius: Appearance.rounding.normal
        topRightRadius: Appearance.rounding.normal
        bottomLeftRadius: Appearance.rounding.unsharpenmore
        bottomRightRadius: Appearance.rounding.unsharpenmore

        ConfigSwitch {
            id: allSwitchItem
            objectName: "barMonitorAll"
            anchors { fill: parent; margins: 8 }
            buttonIcon: "tv_displays"
            text: Translation.tr("All")
            onClicked: root.configEntry.screenList = []

            Binding {
                target: allSwitchItem
                property: "checked"
                value: root.configEntry.screenList.length === 0
                restoreMode: Binding.RestoreBinding
            }
        }
    }

    Repeater {
        model: root.monitorNames
        delegate: Rectangle {
            id: monitorRow
            required property var modelData
            required property int index
            readonly property bool isLast: index === root.monitorNames.length - 1

            Layout.fillWidth: true
            implicitHeight: switchItem.implicitHeight + 16 + 8
            color: Appearance.colors.colLayer1
            topLeftRadius:     Appearance.rounding.unsharpenmore
            topRightRadius:    Appearance.rounding.unsharpenmore
            bottomLeftRadius:  isLast ? Appearance.rounding.normal : Appearance.rounding.unsharpenmore
            bottomRightRadius: isLast ? Appearance.rounding.normal : Appearance.rounding.unsharpenmore

            ConfigSwitch {
                id: switchItem
                objectName: "barMonitorSwitch-" + monitorRow.modelData
                anchors { fill: parent; margins: 8 }
                buttonIcon: "monitor"
                text: monitorRow.modelData
                onClicked: root.configEntry.screenList = MonitorSelection.toggle(root.configEntry.screenList, monitorRow.modelData)

                Binding {
                    target: switchItem
                    property: "checked"
                    value: MonitorSelection.isSelected(root.configEntry.screenList, monitorRow.modelData)
                    restoreMode: Binding.RestoreBinding
                }
            }
        }
    }
}
