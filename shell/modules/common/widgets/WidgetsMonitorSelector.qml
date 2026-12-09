import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.services
import QtQuick
import QtQuick.Layouts

Flow {
    id: root
    objectName: "widgetsMonitorSelector"
    required property var configEntry
    Layout.fillWidth: true
    spacing: 2

    readonly property var monitorNames: MonitorSelection.namesFor(root.configEntry.screenList)

    SelectionGroupButton {
        objectName: "widgetMonitorAll"
        leftmost: true
        rightmost: root.monitorNames.length === 0
        buttonIcon: "tv_displays"
        buttonText: Translation.tr("All")
        toggled: root.configEntry.screenList.length === 0
        onClicked: root.configEntry.screenList = []
    }

    Repeater {
        model: root.monitorNames
        delegate: SelectionGroupButton {
            required property var modelData
            required property int index
            objectName: "widgetMonitorSwitch-" + modelData
            leftmost: false
            rightmost: index === root.monitorNames.length - 1
            buttonIcon: "monitor"
            buttonText: modelData
            toggled: MonitorSelection.isSelected(root.configEntry.screenList, modelData)
            onClicked: root.configEntry.screenList = MonitorSelection.toggle(root.configEntry.screenList, modelData)
        }
    }
    SelectionGroupButton {
        leftmost: false
        rightmost: true
        buttonIcon: "page_footer"
        buttonText: Translation.tr("")
    }
}
