import qs
import qs.services
import qs.modules.common
import qs.modules.common.models
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Layouts
import Quickshell
import QtQuick.Controls
import Quickshell.Wayland
import Quickshell.Widgets
import Qt5Compat.GraphicalEffects

Item {
    id: root
    property color contentColor: Appearance.colors.colOnLayer0
    property bool contentColorOverridden: false
    property bool vertical: false
    readonly property var monitor: WM.monitorFor(root.QsWindow.window?.screen)
    readonly property Toplevel activeWindow: ToplevelManager.activeToplevel
    property string activeWindowAddress: activeWindow?.HyprlandToplevel?.address ? `0x${activeWindow.HyprlandToplevel.address}` : ""
    property bool focusingThisMonitor: WM.focusedMonitor?.name === monitor?.name
    // On KWin the selected window already includes focus, validated against
    // this bar's output. A global Wayland toplevel can belong to another bar.
    readonly property bool useActiveToplevel: WM.compositor !== "kwin" && root.focusingThisMonitor && !!root.activeWindow?.activated
    readonly property var barWindow: WM.barWindowForMonitor(root.monitor?.name ?? "")

    property string activeAppClass: {
        if (!root.useActiveToplevel)
            return root.barWindow?.class ?? ""
        return root.activeWindow?.appId ?? root.barWindow?.class ?? ""
    }

    property var mainAppIconSource: {
        if (!root.activeAppClass || root.activeAppClass === "")
            return SystemAppearance.iconPath("user-desktop", "image-missing")
        return SystemAppearance.iconPath(AppSearch.guessIcon(root.activeAppClass), 
            SystemAppearance.iconPath("user-desktop", "image-missing"))     // ← fallback Desktop
    }

    Component.onCompleted: {
        console.log("appId:", root.activeWindow?.appId)
        console.log("class:", root.barWindow?.class)
        console.log("guessIcon:", AppSearch.guessIcon(root.activeAppClass))
        console.log("iconPath:", root.mainAppIconSource)
    }

    implicitWidth:  vertical ? Appearance.sizes.verticalBarWidth : Math.min(colLayout.implicitWidth + 12, 280)
    implicitHeight: vertical ? iconItem.implicitHeight : Appearance.sizes.barHeight

    // Vertical
    Item {
        id: iconItem
        visible: root.vertical
        anchors.centerIn: parent
        implicitWidth: 22
        implicitHeight: 22

        IconImage {
            anchors.centerIn: parent
            source: root.mainAppIconSource
            implicitSize: 18
            visible: root.mainAppIconSource !== ""
        }
    }

    // Horizontal
    ColumnLayout {
        id: colLayout
        visible: !root.vertical
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: 6
        spacing: -4

        StyledText {
            Layout.fillWidth: true
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: root.contentColorOverridden ? Qt.alpha(root.contentColor, 0.7) : Appearance.colors.colSubtext
            elide: Text.ElideRight
            text: root.useActiveToplevel && root.barWindow ?
                root.activeWindow?.appId :
                (root.barWindow?.class) ?? Translation.tr("Desktop")
        }
        StyledText {
            Layout.fillWidth: true
            font.pixelSize: Appearance.font.pixelSize.small
            color: root.contentColor
            elide: Text.ElideRight
            text: root.useActiveToplevel && root.barWindow ?
                root.activeWindow?.title :
                (root.barWindow?.title) ?? `${Translation.tr("Workspace")} ${WM.activeWorkspaceForMonitor(monitor?.name)?.id ?? 1}`
        }
    }
}
