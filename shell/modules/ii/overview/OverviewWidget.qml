
pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import Qt5Compat.GraphicalEffects
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

Item {
    id: root
    required property var screen
    readonly property var monitor: WM.monitorFor(screen)
    readonly property var toplevels: ToplevelManager.toplevels
    readonly property var kwinWindows: WM.windowList
    // Clamp to avoid lock-screen temp workspace (2147483647 - N) leaking into UI
    readonly property int effectiveActiveWorkspaceId: Math.max(1, Math.min(100, monitor?.activeWorkspace?.id ?? 1))
    readonly property int workspacesShown: Config.options.overview.rows * Config.options.overview.columns
    readonly property int workspaceGroup: Math.floor((effectiveActiveWorkspaceId - 1) / workspacesShown)
    property bool monitorIsFocused: (WM.focusedMonitor?.name == monitor.name)
    property var windows: HyprlandData.windowList
    property var windowByAddress: HyprlandData.windowByAddress
    property var windowAddresses: HyprlandData.addresses
    property var monitorData: HyprlandData.monitors.find(m => m.id === root.monitor?.id)
    property real scale: Config.options.overview.scale
    property color activeBorderColor: Appearance.colors.colSecondary

    readonly property bool kwinBackend: WM.compositor === "kwin"
    // Panel struts from the active backend (Hyprland monitorData or KWin
    // workspace.clientArea via KWinBridge). Falls back to [0, 0, 0, 0] when
    // unavailable, preserving full-screen geometry without stretching windows.
    readonly property var effectiveReserved: root.kwinBackend
        ? (root.monitor?.reserved ?? monitorData?.reserved)
        : (monitorData?.reserved ?? root.monitor?.reserved)
    readonly property real reservedLeft: effectiveReserved?.[0] ?? 0
    readonly property real reservedTop: effectiveReserved?.[1] ?? 0
    readonly property real reservedRight: effectiveReserved?.[2] ?? 0
    readonly property real reservedBottom: effectiveReserved?.[3] ?? 0
    readonly property bool monitorRotated: (monitorData?.transform ?? 0) % 2 === 1
    // Screen area left for windows, before the overview scale is applied.
    readonly property real usableScreenWidth: Math.max(1, monitorRotated
        ? (monitor?.height ?? 1) - reservedLeft - reservedRight
        : (monitor?.width ?? 1) - reservedLeft - reservedRight)
    readonly property real usableScreenHeight: Math.max(1, monitorRotated
        ? (monitor?.width ?? 1) - reservedTop - reservedBottom
        : (monitor?.height ?? 1) - reservedTop - reservedBottom)

    // Screen rect that window geometry is projected from onto a workspace cell.
    readonly property real previewAreaX: (monitor?.x ?? 0) + reservedLeft
    readonly property real previewAreaY: (monitor?.y ?? 0) + reservedTop
    readonly property real previewAreaWidth: root.usableScreenWidth
    readonly property real previewAreaHeight: root.usableScreenHeight

    property real workspaceImplicitWidth: root.usableScreenWidth * root.scale / (monitor?.scale ?? 1)
    property real workspaceImplicitHeight: root.usableScreenHeight * root.scale / (monitor?.scale ?? 1)
    property real largeWorkspaceRadius: Appearance.rounding.large
    property real smallWorkspaceRadius: Appearance.rounding.verysmall

    property real workspaceNumberMargin: 80
    property real workspaceNumberSize: 250 * monitor.scale
    property int workspaceZ: 0
    property int windowZ: 1
    property int windowDraggingZ: 99999
    property real workspaceSpacing: 5

    property int draggingFromWorkspace: -1
    property int draggingTargetWorkspace: -1

    implicitWidth: overviewBackground.implicitWidth + Appearance.sizes.elevationMargin * 2
    implicitHeight: overviewBackground.implicitHeight + Appearance.sizes.elevationMargin * 2

    property Component windowComponent: OverviewWindow {}
    property list<OverviewWindow> windowWidgets: []
    
    function getWsRow(ws) {
        // 1-indexed workspace, 0-indexed row
        var normalRow = Math.floor((ws - 1) / Config.options.overview.columns) % Config.options.overview.rows;
        return (Config.options.overview.orderBottomUp ? Config.options.overview.rows - normalRow - 1 : normalRow);
    }
    function getWsColumn(ws) {
        // 1-indexed workspace, 0-indexed column
        var normalCol = (ws - 1) % Config.options.overview.columns;
        return (Config.options.overview.orderRightLeft ? Config.options.overview.columns - normalCol - 1 : normalCol);
    }
    function getWsInCell(ri, ci) {
        // 1-indexed workspace, 0-indexed row and column index
        return (Config.options.overview.orderBottomUp ? Config.options.overview.rows - ri - 1 : ri) * Config.options.overview.columns + (Config.options.overview.orderRightLeft ? Config.options.overview.columns - ci - 1 : ci) + 1
    }

    StyledRectangularShadow {
        target: overviewBackground
    }
    Rectangle { // Background
        id: overviewBackground
        WindowGlass {
            anchors.fill: parent
            glassEnabled: (parent?.color.a ?? 0) > 0
            cardRadius: parent?.radius ?? 0
            tint: parent?.color ?? 'transparent'
        }
        property real padding: 10
        anchors.fill: parent
        anchors.margins: Appearance.sizes.elevationMargin

        implicitWidth: workspaceColumnLayout.implicitWidth + padding * 2
        implicitHeight: workspaceColumnLayout.implicitHeight + padding * 2
        radius: root.largeWorkspaceRadius + padding
        color: Appearance.colors.colUiSurfaceContainer

        Column { // Workspaces
            id: workspaceColumnLayout

            z: root.workspaceZ
            anchors.centerIn: parent
            spacing: workspaceSpacing
            
            Repeater {
                model: Config.options.overview.rows
                delegate: Row {
                    id: row
                    required property int index
                    spacing: workspaceSpacing

                    Repeater { // Workspace repeater
                        model: Config.options.overview.columns
                        Rectangle { // Workspace
                            id: workspace
                            required property int index
                            property int colIndex: index
                            property int workspaceValue: root.workspaceGroup * root.workspacesShown + getWsInCell(row.index, colIndex)
                            property color defaultWorkspaceColor: Appearance.colors.colSurfaceContainerLow
                            property color hoveredWorkspaceColor: ColorUtils.mix(defaultWorkspaceColor, Appearance.colors.colLayer1Hover, 0.1)
                            property color hoveredBorderColor: Appearance.colors.colLayer2Hover
                            property bool hoveredWhileDragging: false

                            implicitWidth: root.workspaceImplicitWidth
                            implicitHeight: root.workspaceImplicitHeight
                            color: hoveredWhileDragging ? hoveredWorkspaceColor : defaultWorkspaceColor
                            property bool workspaceAtLeft: colIndex === 0
                            property bool workspaceAtRight: colIndex === Config.options.overview.columns - 1
                            property bool workspaceAtTop: row.index === 0
                            property bool workspaceAtBottom: row.index === Config.options.overview.rows - 1
                            topLeftRadius: (workspaceAtLeft && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            topRightRadius: (workspaceAtRight && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            bottomLeftRadius: (workspaceAtLeft && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            bottomRightRadius: (workspaceAtRight && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                            border.width: 2
                            border.color: hoveredWhileDragging ? hoveredBorderColor : "transparent"

                            StyledText {
                                anchors.centerIn: parent
                                text: workspace.workspaceValue
                                font {
                                    pixelSize: root.workspaceNumberSize * root.scale
                                    weight: Font.DemiBold
                                    family: Appearance.font.family.expressive
                                }
                                color: ColorUtils.transparentize(Appearance.colors.colOnLayer1, 0.8)
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }

                            MouseArea {
                                id: workspaceArea
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton
                                onPressed: {
                                    if (root.draggingTargetWorkspace === -1) {
                                        GlobalStates.overviewOpen = false
                                        WM.dispatch(`hl.dsp.focus({ workspace = ${workspace.workspaceValue} })`)
                                    }
                                }
                            }

                            DropArea {
                                anchors.fill: parent
                                onEntered: {
                                    root.draggingTargetWorkspace = workspace.workspaceValue
                                    if (root.draggingFromWorkspace == root.draggingTargetWorkspace) return;
                                    hoveredWhileDragging = true
                                }
                                onExited: {
                                    hoveredWhileDragging = false
                                    if (root.draggingTargetWorkspace == workspace.workspaceValue) root.draggingTargetWorkspace = -1
                                }
                            }

                        }
                    }
                }
            }
        }

        Item { // Windows & focused workspace indicator
            id: windowSpace
            anchors.centerIn: parent
            implicitWidth: workspaceColumnLayout.implicitWidth
            implicitHeight: workspaceColumnLayout.implicitHeight

            Repeater { // Window repeater
                model: ScriptModel {
                    values: {
                        // console.log(JSON.stringify(ToplevelManager.toplevels.values.map(t => t), null, 2))
                        return ToplevelManager.toplevels.values.filter((toplevel) => {
                            const address = `0x${toplevel.HyprlandToplevel?.address}`
                            var win = windowByAddress[address]
                            const inWorkspaceGroup = (root.workspaceGroup * root.workspacesShown < win?.workspace?.id && win?.workspace?.id <= (root.workspaceGroup + 1) * root.workspacesShown)
                            return inWorkspaceGroup;
                        })
                    }
                }
                delegate: OverviewWindow {
                    id: window
                    required property var modelData
                    property int monitorId: windowData?.monitor
                    property var monitor: HyprlandData.monitors.find(m => m.id == monitorId)
                    property var address: `0x${modelData.HyprlandToplevel.address}`
                    toplevel: modelData
                    monitorData: this.monitor
                    scale: root.scale
                    widgetMonitor: HyprlandData.monitors.find(m => m.id == root.monitor.id)
                    windowData: windowByAddress[address]
                    workspaceWidth: root.workspaceImplicitWidth
                    workspaceHeight: root.workspaceImplicitHeight

                    property bool atInitPosition: (initX == x && initY == y)
                    property real dragStartX: 0
                    property real dragStartY: 0

                    // Offset on the canvas
                    property int workspaceColIndex: getWsColumn(windowData?.workspace.id)
                    property int workspaceRowIndex: getWsRow(windowData?.workspace.id)
                    xOffset: (root.workspaceImplicitWidth + workspaceSpacing) * workspaceColIndex
                    yOffset: (root.workspaceImplicitHeight + workspaceSpacing) * workspaceRowIndex
                    property real xWithinWorkspaceWidget: Math.max((windowData?.at[0] - (monitor?.x ?? 0) - monitorData?.reserved[0]) * root.scale, 0)
                    property real yWithinWorkspaceWidget: Math.max((windowData?.at[1] - (monitor?.y ?? 0) - monitorData?.reserved[1]) * root.scale, 0)

                    // Radius
                    property real minRadius: Appearance.rounding.small
                    property bool workspaceAtLeft: workspaceColIndex === 0
                    property bool workspaceAtRight: workspaceColIndex === Config.options.overview.columns - 1
                    property bool workspaceAtTop: workspaceRowIndex === 0
                    property bool workspaceAtBottom: workspaceRowIndex === Config.options.overview.rows - 1
                    property bool workspaceAtTopLeft: (workspaceAtLeft && workspaceAtTop) 
                    property bool workspaceAtTopRight: (workspaceAtRight && workspaceAtTop) 
                    property bool workspaceAtBottomLeft: (workspaceAtLeft && workspaceAtBottom) 
                    property bool workspaceAtBottomRight: (workspaceAtRight && workspaceAtBottom) 
                    property real distanceFromLeftEdge: xWithinWorkspaceWidget
                    property real distanceFromRightEdge: root.workspaceImplicitWidth - (xWithinWorkspaceWidget + targetWindowWidth)
                    property real distanceFromTopEdge: yWithinWorkspaceWidget
                    property real distanceFromBottomEdge: root.workspaceImplicitHeight - (yWithinWorkspaceWidget + targetWindowHeight)
                    property real distanceFromTopLeftCorner: Math.max(distanceFromLeftEdge, distanceFromTopEdge)
                    property real distanceFromTopRightCorner: Math.max(distanceFromRightEdge, distanceFromTopEdge)
                    property real distanceFromBottomLeftCorner: Math.max(distanceFromLeftEdge, distanceFromBottomEdge)
                    property real distanceFromBottomRightCorner: Math.max(distanceFromRightEdge, distanceFromBottomEdge)
                    topLeftRadius: Math.max((workspaceAtTopLeft ? root.largeWorkspaceRadius : root.smallWorkspaceRadius) - distanceFromTopLeftCorner, minRadius)
                    topRightRadius: Math.max((workspaceAtTopRight ? root.largeWorkspaceRadius : root.smallWorkspaceRadius) - distanceFromTopRightCorner, minRadius)
                    bottomLeftRadius: Math.max((workspaceAtBottomLeft ? root.largeWorkspaceRadius : root.smallWorkspaceRadius) - distanceFromBottomLeftCorner, minRadius)
                    bottomRightRadius: Math.max((workspaceAtBottomRight ? root.largeWorkspaceRadius : root.smallWorkspaceRadius) - distanceFromBottomRightCorner, minRadius)

                    Timer {
                        id: updateWindowPosition
                        interval: Config.options.hacks.arbitraryRaceConditionDelay
                        repeat: false
                        running: false
                        onTriggered: {
                            window.x = Math.round(xWithinWorkspaceWidget + xOffset)
                            window.y = Math.round(yWithinWorkspaceWidget + yOffset)
                        }
                    }

                    z: Drag.active ? root.windowDraggingZ : (root.windowZ + windowData?.floating + windowData?.fullscreen * 2)
                    Drag.hotSpot.x: width / 2
                    Drag.hotSpot.y: height / 2
                    MouseArea {
                        id: dragArea
                        anchors.fill: parent
                        hoverEnabled: true
                        onEntered: hovered = true // For hover color change
                        onExited: hovered = false // For hover color change
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                        drag.target: parent
                        onPressed: (mouse) => {
                            root.draggingFromWorkspace = windowData?.workspace.id
                            window.pressed = true
                            window.dragging = true
                            // Stop any lingering Behavior animation from previous release
                            window.x = window.x
                            window.y = window.y
                            window.dragStartX = window.x
                            window.dragStartY = window.y
                            window.Drag.active = true
                            window.Drag.source = window
                            window.Drag.hotSpot.x = mouse.x
                            window.Drag.hotSpot.y = mouse.y
                        }
                        onReleased: {
                            const targetWorkspace = root.draggingTargetWorkspace
                            window.pressed = false
                            window.dragging = false
                            window.Drag.active = false
                            root.draggingFromWorkspace = -1
                            if (targetWorkspace !== -1 && targetWorkspace !== windowData?.workspace.id) {
                                if (!window.windowData.floating) {
                                    WM.dispatch(`hl.dsp.window.move({ workspace = ${targetWorkspace}, follow = false, window = "address:${window.windowData?.address}" })`)
                                    // Animate non-float: predict final size (will fill workspace if alone)
                                    const targetColIndex = getWsColumn(targetWorkspace)
                                    const targetRowIndex = getWsRow(targetWorkspace)
                                    const targetXOffset = (root.workspaceImplicitWidth + workspaceSpacing) * targetColIndex
                                    const targetYOffset = (root.workspaceImplicitHeight + workspaceSpacing) * targetRowIndex
                                    // Check if target workspace will have other windows
                                    var otherWinCount = 0
                                    var toplevels = ToplevelManager.toplevels.values
                                    for (var i = 0; i < toplevels.length; i++) {
                                        var t = toplevels[i]
                                        var h = t.HyprlandToplevel
                                        if (!h) continue
                                        var addr = `0x${h.address}`
                                        if (addr === window.windowData?.address) continue
                                        var w = windowByAddress[addr]
                                        if (w && !w.floating && w.workspace?.id === targetWorkspace) otherWinCount++
                                    }
                                    // If alone, use workspace size for centering; otherwise use current window size
                                    var finalW = otherWinCount === 0 ? root.workspaceImplicitWidth : window.width
                                    var finalH = otherWinCount === 0 ? root.workspaceImplicitHeight : window.height
                                    window.x = targetXOffset + (root.workspaceImplicitWidth - finalW) / 2
                                    window.y = targetYOffset + (root.workspaceImplicitHeight - finalH) / 2
                                } else {
                                    // Float: keep consistent screen position across workspaces
                                    WM.dispatch(`hl.dsp.window.move({ workspace = ${targetWorkspace}, follow = false, window = "address:${window.windowData?.address}" })`)
                                    // Use captured dragStart position (most accurate) instead of initX (may be stale)
                                    const percentageX = (window.dragStartX - xOffset) / root.workspaceImplicitWidth
                                    const percentageY = (window.dragStartY - yOffset) / root.workspaceImplicitHeight
                                    const targetColIndex = getWsColumn(targetWorkspace)
                                    const targetRowIndex = getWsRow(targetWorkspace)
                                    const targetXOffset = (root.workspaceImplicitWidth + workspaceSpacing) * targetColIndex
                                    const targetYOffset = (root.workspaceImplicitHeight + workspaceSpacing) * targetRowIndex
                                    window.x = targetXOffset + percentageX * root.workspaceImplicitWidth
                                    window.y = targetYOffset + percentageY * root.workspaceImplicitHeight
                                }
                            }
                            else {
                                if (!window.windowData.floating) {
                                    updateWindowPosition.restart()
                                    return
                                }
                                const percentageX = (window.x - xOffset) / root.workspaceImplicitWidth
                                const percentageY = (window.y - yOffset) / root.workspaceImplicitHeight
                                WM.dispatch(`hl.dsp.window.move({ x = "${percentageX * root.screen.width}", y = "${percentageY * root.screen.height}", window = "address:${window.windowData?.address}" })`)
                            }
                        }
                        onClicked: (event) => {
                            if (!windowData) return;

                            if (event.button === Qt.LeftButton) {
                                GlobalStates.overviewOpen = false
                                WM.dispatch(`hl.dsp.focus({ window = "address:${windowData.address}" })`)
                                event.accepted = true
                            } else if (event.button === Qt.MiddleButton) {
                                WM.dispatch(`hl.dsp.window.close({ window = "address:${windowData.address}" })`)
                                event.accepted = true
                            }
                        }

                        StyledToolTip {
                            extraVisibleCondition: false
                            alternativeVisibleCondition: dragArea.containsMouse && !window.Drag.active
                            text: `${windowData?.title}\n[${windowData?.class}] ${windowData?.xwayland ? "[XWayland] " : ""}`
                        }
                    }
                }
            }

            Repeater { // KWin window previews
                model: ScriptModel {
                    values: WM.compositor === "kwin" ? root.kwinWindows : []
                }

                delegate: Rectangle {
                    id: kwinWindow
                    required property var modelData
                    color: "transparent"

                    readonly property int wsId: modelData.workspaceId ?? 1
                    property int pendingWorkspaceId: -1
                    readonly property int effectiveWsId: kwinWindow.pendingWorkspaceId !== -1
                        ? kwinWindow.pendingWorkspaceId
                        : kwinWindow.wsId
                    readonly property int wsCol: root.getWsColumn(effectiveWsId)
                    readonly property int wsRow: root.getWsRow(effectiveWsId)
                    readonly property bool inGroup: root.workspaceGroup * root.workspacesShown < effectiveWsId
                        && effectiveWsId <= (root.workspaceGroup + 1) * root.workspacesShown
                    readonly property bool onScreen: (modelData.output ?? "") === ""
                        || modelData.output === root.monitor?.name
                    readonly property real sx: root.workspaceImplicitWidth / root.previewAreaWidth
                    readonly property real sy: root.workspaceImplicitHeight / root.previewAreaHeight
                    // A fullscreen window covers the panels too, so it fills the
                    // whole cell; a maximized one already equals the work area.
                    readonly property bool fillsWorkspace: modelData.fullscreen === true
                    readonly property real previewWidth: fillsWorkspace
                        ? root.workspaceImplicitWidth
                        : Math.min(root.workspaceImplicitWidth,
                            Math.max(60, (modelData.width ?? 0) * sx))
                    readonly property real previewHeight: fillsWorkspace
                        ? root.workspaceImplicitHeight
                        : Math.min(root.workspaceImplicitHeight,
                            Math.max(40, (modelData.height ?? 0) * sy))
                    readonly property real previewX: fillsWorkspace ? 0 : Math.max(0, Math.min(
                        ((modelData.x ?? 0) - root.previewAreaX) * sx,
                        root.workspaceImplicitWidth - previewWidth))
                    readonly property real previewY: fillsWorkspace ? 0 : Math.max(0, Math.min(
                        ((modelData.y ?? 0) - root.previewAreaY) * sy,
                        root.workspaceImplicitHeight - previewHeight))
                    readonly property real targetX: (root.workspaceImplicitWidth + root.workspaceSpacing) * wsCol + previewX
                    readonly property real targetY: (root.workspaceImplicitHeight + root.workspaceSpacing) * wsRow + previewY
                    readonly property bool compact: width < 140 || height < 90
                    readonly property string appIcon: SystemAppearance.iconPath(
                        AppSearch.guessIcon(modelData.appId ?? modelData.class), "image-missing")

                    property bool pressed: false
                    property bool dragging: false
                    property bool dragMoved: false
                    property real dragStartX: 0
                    property real dragStartY: 0

                    function resetPositionBinding() {
                        kwinWindow.x = Qt.binding(() => kwinWindow.targetX);
                        kwinWindow.y = Qt.binding(() => kwinWindow.targetY);
                    }

                    onWsIdChanged: {
                        if (kwinWindow.pendingWorkspaceId !== -1 && kwinWindow.wsId === kwinWindow.pendingWorkspaceId) {
                            kwinWindow.pendingWorkspaceId = -1;
                            pendingResetTimer.stop();
                        }
                    }

                    Timer {
                        id: pendingResetTimer
                        interval: 800
                        repeat: false
                        onTriggered: kwinWindow.pendingWorkspaceId = -1
                    }

                    visible: inGroup && onScreen && !modelData.minimized
                    x: targetX
                    y: targetY
                    width: previewWidth
                    height: previewHeight
                    z: kwinWindow.Drag.active ? root.windowDraggingZ : (root.windowZ + 1 + (modelData.stackOrder ?? index) + (modelData.focused ? 1000 : 0))
                    Drag.hotSpot.x: width / 2
                    Drag.hotSpot.y: height / 2

                    Behavior on x {
                        enabled: !kwinWindow.Drag.active && !kwinWindow.dragging
                        animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                    }
                    Behavior on y {
                        enabled: !kwinWindow.Drag.active && !kwinWindow.dragging
                        animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                    }

                    radius: root.smallWorkspaceRadius
                    border.width: 2
                    border.color: modelData.focused ? root.activeBorderColor : "transparent"
                    layer.enabled: true
                    layer.effect: OpacityMask {
                        maskSource: Rectangle {
                            width: kwinWindow.width
                            height: kwinWindow.height
                            radius: root.smallWorkspaceRadius
                        }
                    }

                    KWinWindowPreview {
                        anchors.fill: parent
                        windowId: kwinWindow.modelData.id ?? ""
                        cacheKey: "overview-" + (root.monitor?.name ?? "")
                        windowWidth: kwinWindow.modelData.width ?? 0
                        windowHeight: kwinWindow.modelData.height ?? 0
                        active: GlobalStates.overviewOpen && kwinWindow.visible
                        live: false
                        maxWidth: 640
                        maxHeight: 400
                        captureScale: 1
                    }

                    Rectangle { // Hover / press feedback and outline
                        anchors.fill: parent
                        radius: root.smallWorkspaceRadius
                        color: kwinWindow.pressed
                            ? ColorUtils.transparentize(Appearance.colors.colLayer2Active, 0.55)
                            : kwinMouse.containsMouse
                                ? ColorUtils.transparentize(Appearance.colors.colLayer2Hover, 0.75)
                                : "transparent"
                        border.width: 1
                        border.color: ColorUtils.transparentize(Appearance.m3colors.m3outline, 0.88)
                    }

                    Image { // App icon
                        source: kwinWindow.appIcon
                        sourceSize: Qt.size(width, height)
                        width: Math.min(kwinWindow.width, kwinWindow.height)
                            * (kwinWindow.compact ? 0.45 : 0.26)
                        height: width
                        x: Config.options.overview.centerIcons ? (kwinWindow.width - width) / 2 : 6
                        y: Config.options.overview.centerIcons ? (kwinWindow.height - height) / 2 : 6
                        smooth: true
                    }

                    MouseArea {
                        id: kwinMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: kwinWindow.dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                        drag.target: kwinWindow
                        onPressed: (mouse) => {
                            if (mouse.button !== Qt.LeftButton)
                                return;
                            kwinWindow.pressed = true;
                            kwinWindow.dragging = true;
                            kwinWindow.dragMoved = false;
                            // Break any running snap animation and lock current coords before drag.
                            kwinWindow.x = kwinWindow.x;
                            kwinWindow.y = kwinWindow.y;
                            kwinWindow.dragStartX = kwinWindow.x;
                            kwinWindow.dragStartY = kwinWindow.y;
                            root.draggingFromWorkspace = kwinWindow.wsId;
                            kwinWindow.Drag.source = kwinWindow;
                            kwinWindow.Drag.hotSpot.x = mouse.x;
                            kwinWindow.Drag.hotSpot.y = mouse.y;
                            kwinWindow.Drag.active = true;
                        }
                        onPositionChanged: {
                            if (kwinWindow.pressed && (kwinMouse.drag.active
                                    || Math.hypot(kwinWindow.x - kwinWindow.dragStartX, kwinWindow.y - kwinWindow.dragStartY) > 4)) {
                                kwinWindow.dragMoved = true;
                            }
                        }
                        onReleased: (mouse) => {
                            if (mouse.button !== Qt.LeftButton) {
                                kwinWindow.resetPositionBinding();
                                return;
                            }
                            const targetWorkspace = root.draggingTargetWorkspace;
                            const moved = kwinWindow.dragMoved || kwinMouse.drag.active;
                            kwinWindow.pressed = false;
                            kwinWindow.dragging = false;
                            kwinWindow.Drag.active = false;
                            root.draggingFromWorkspace = -1;
                            if (moved && targetWorkspace !== -1 && targetWorkspace !== kwinWindow.wsId) {
                                kwinWindow.pendingWorkspaceId = targetWorkspace;
                                pendingResetTimer.restart();
                                kwinWindow.resetPositionBinding();
                                WM.moveWindowToWorkspace(kwinWindow.modelData.id, targetWorkspace);
                            } else {
                                kwinWindow.resetPositionBinding();
                            }
                        }
                        onCanceled: {
                            kwinWindow.pressed = false;
                            kwinWindow.dragging = false;
                            kwinWindow.dragMoved = false;
                            kwinWindow.Drag.active = false;
                            if (root.draggingFromWorkspace === kwinWindow.wsId)
                                root.draggingFromWorkspace = -1;
                            kwinWindow.resetPositionBinding();
                        }
                        onClicked: (event) => {
                            if (event.button === Qt.LeftButton) {
                                if (kwinWindow.dragMoved)
                                    return;
                                WM.focusWindow(kwinWindow.modelData.id);
                                GlobalStates.overviewOpen = false;
                                event.accepted = true;
                            } else if (event.button === Qt.MiddleButton) {
                                WM.closeWindow(kwinWindow.modelData.id);
                                event.accepted = true;
                            }
                        }
                    }
                }
            }

            Rectangle { // Focused workspace indicator
                id: focusedWorkspaceIndicator
                property int rowIndex: getWsRow(root.effectiveActiveWorkspaceId)
                property int colIndex: getWsColumn(root.effectiveActiveWorkspaceId)
                x: (root.workspaceImplicitWidth + workspaceSpacing) * colIndex
                y: (root.workspaceImplicitHeight + workspaceSpacing) * rowIndex
                z: root.windowZ
                width: root.workspaceImplicitWidth
                height: root.workspaceImplicitHeight
                color: "transparent"
                property bool workspaceAtLeft: colIndex === 0
                property bool workspaceAtRight: colIndex === Config.options.overview.columns - 1
                property bool workspaceAtTop: rowIndex === 0
                property bool workspaceAtBottom: rowIndex === Config.options.overview.rows - 1
                topLeftRadius: (workspaceAtLeft && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                topRightRadius: (workspaceAtRight && workspaceAtTop) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                bottomLeftRadius: (workspaceAtLeft && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                bottomRightRadius: (workspaceAtRight && workspaceAtBottom) ? root.largeWorkspaceRadius : root.smallWorkspaceRadius
                border.width: 2
                border.color: root.activeBorderColor
                Behavior on x {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }
                Behavior on y {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }
                Behavior on topLeftRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
                Behavior on topRightRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
                Behavior on bottomLeftRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
                Behavior on bottomRightRadius {
                    animation: Appearance.animation.elementMoveEnter.numberAnimation.createObject(this)
                }
            }
        }
    }
}