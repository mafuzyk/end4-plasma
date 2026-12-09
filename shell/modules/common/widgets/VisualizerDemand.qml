import QtQuick
import qs.services

QtObject {
    id: root
    property bool active: false

    onActiveChanged: AudioVisualizer.setDemand(root, active)
    Component.onCompleted: AudioVisualizer.setDemand(root, active)
    Component.onDestruction: AudioVisualizer.setDemand(root, false)
}
