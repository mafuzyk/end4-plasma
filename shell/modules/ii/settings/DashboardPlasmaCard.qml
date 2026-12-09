import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.modules.common
import qs.modules.common.widgets
/**
 * Native Plasma control card for one domain (desktops, keyboard, cursor,
 * pointer, effects, nightLight, idleLock, power, displays).
 *
 * Edits are drafted locally through PlasmaSettings and only written when the
 * check button is pressed. The open-in-System-Settings button stays as the
 * fallback for everything this card does not cover.
 */
DashboardCard {
    id: root
    property string domain: "desktops"
    property string title: ""
    property string subtitle: ""
    property string icon: "tune"
    property string kcm: ""
    property var tileShape: MaterialShape.Shape.Cookie6Sided
    property string errorText: ""
    readonly property var snap: PlasmaSettings.snapshot[root.domain] ?? ({})
    readonly property var draft: PlasmaSettings.draft[root.domain] ?? ({})
    readonly property bool dirty: PlasmaSettings.dirty(root.domain)
    readonly property var layouts: root.snap.layouts ?? []
    readonly property var themes: root.snap.themes ?? []
    readonly property var pointerDevices: root.snap.devices ?? []
    readonly property var pointerSelected: root.pointerDevices.find(device => device.sysName === root.draft.device)
        ?? root.pointerDevices[0] ?? ({})
    readonly property bool isTouchpad: root.pointerSelected.touchpad === true
    readonly property var borderSizes: [
        "None", "NoSides", "Tiny", "Normal", "Large", "VeryLarge", "Huge", "VeryHuge", "Oversized"
    ]
    readonly property var outputs: root.snap.outputs ?? []
    readonly property var displayOutputs: PlasmaSettings.visibleDisplayOutputs(root.outputs)
    readonly property var displaySelected: root.displayOutputs.find(output => output.id === root.draft.outputId)
        ?? root.displayOutputs[0] ?? ({})
    readonly property var displayModes: root.displaySelected.modes ?? []
    readonly property var displayScales: PlasmaSettings.displayScaleOptions(root.draft.scale)
    readonly property var profileChoices: root.snap.profileChoices ?? []
    readonly property var suspendActions: [0, 1, 2, 8]
    // Container surface, matching the dashboard cards that hold controls
    // (DashboardSliderCard / DashboardTextCard). A plain layer-1 card left the
    // Plasma group as the only flat card family on the page.
    tint: Appearance.colors.colSecondaryContainer
    readonly property color onTint: Appearance.colors.colOnSecondaryContainer
    readonly property color controlTint: Appearance.colors.colSecondaryContainerHover
    readonly property color controlActive: Appearance.colors.colSecondaryContainerActive
    readonly property color accentTint: Appearance.colors.colSecondary
    readonly property color onAccentTint: Appearance.colors.colOnSecondary
    readonly property bool displayLocked: root.domain === "displays" && PlasmaSettings.pendingDisplayRollback !== null
    // Content-driven height for the scrollable settings page (Minimal /
    // Default). In the dashboard grid the tile anchors fill(), so this is only
    // used when the card is allowed to size itself.
    implicitHeight: cardBody.implicitHeight + cardBody.anchors.margins * 2
    function suspendActionLabel(value) {
        if (value === 1)
            return Translation.tr("Sleep");
        if (value === 2)
            return Translation.tr("Hibernate");
        if (value === 8)
            return Translation.tr("Shutdown");
        return Translation.tr("Off");
    }
    function outputDetail(output) {
        if (output.connected === false)
            return Translation.tr("Disconnected");
        if (output.enabled === false)
            return Translation.tr("Disabled");
        const size = (output.width > 0 && output.height > 0)
            ? output.width + "×" + output.height + "@" + Math.round(Number(output.refreshRate ?? 0)) + " Hz"
            : Translation.tr("No mode");
        const scale = Number(output.scale ?? 1);
        let text = size + " · " + scale.toFixed(2) + "×";
        if (output.brightness !== null && output.brightness !== undefined)
            text += " · " + Math.round(Number(output.brightness) * 100) + "%";
        return text;
    }
    function modeLabel(modeId) {
        const mode = root.displayModes.find(item => item.id === modeId);
        if (!mode)
            return String(modeId ?? "");
        const size = mode.width > 0 && mode.height > 0 ? mode.width + "×" + mode.height : Translation.tr("Mode");
        const hz = Number(mode.refreshRate ?? 0);
        return hz > 0 ? size + "@" + Math.round(hz) + " Hz" : size;
    }
    function outputLabel(output) {
        const name = String(output.name ?? "");
        if (output.connected === false)
            return name + " · " + Translation.tr("Disconnected");
        if (output.enabled === false)
            return name + " · " + Translation.tr("Disabled");
        return name;
    }
    function cycleDisplayOutput() {
        const ids = root.displayOutputs.map(output => output.id);
        if (ids.length < 2)
            return;
        const index = ids.indexOf(root.draft.outputId);
        PlasmaSettings.selectDisplayOutput(ids[(index + 1) % ids.length]);
    }
    function step(key, delta, minimum, maximum) {
        const current = Number(root.draft[key] ?? 0);
        PlasmaSettings.setDraft(root.domain, key, Math.max(minimum, Math.min(maximum, current + delta)));
    }
    function stepFloat(key, delta, minimum, maximum) {
        const current = Number(root.draft[key] ?? 0);
        const next = Math.round((current + delta) * 100) / 100;
        PlasmaSettings.setDraft(root.domain, key, Math.max(minimum, Math.min(maximum, next)));
    }
    function stepCount(delta) {
        const count = Math.max(1, Math.min(32, Number(root.draft.count ?? 1) + delta));
        PlasmaSettings.setDraft(root.domain, "count", count);
        if (Number(root.draft.rows ?? 1) > count)
            PlasmaSettings.setDraft(root.domain, "rows", count);
    }
    function cycle(key, values) {
        if (!values || values.length === 0)
            return;
        const index = values.indexOf(root.draft[key]);
        PlasmaSettings.setDraft(root.domain, key, values[(index + 1) % values.length]);
    }
    function layoutLabel(index) {
        if (index < 0 || index >= root.layouts.length)
            return Translation.tr("Default");
        return root.layouts[index].displayName ?? root.layouts[index].layout ?? "";
    }
    function themeLabel(name) {
        const found = root.themes.find(item => item.name === name);
        return found ? (found.displayName ?? found.name) : String(name ?? "");
    }
    Connections {
        target: PlasmaSettings
        function onApplied(domain) {
            if (domain === root.domain)
                root.errorText = "";
        }
        function onFailed(domain, message) {
            if (domain === root.domain)
                root.errorText = message;
        }
    }
    Component.onCompleted: PlasmaSettings.refresh()
    component RowLabel: StyledText {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.alignment: Qt.AlignVCenter
        font.pixelSize: Appearance.font.pixelSize.small
        color: root.onTint
        elide: Text.ElideRight
        maximumLineCount: 1
    }
    component Stepper: RowLayout {
        id: stepper
        property string label: ""
        property real value: 0
        property real minimum: 0
        property real maximum: 100
        property real stepSize: 1
        property string suffix: ""
        property string display: ""
        signal stepped(real delta)
        implicitHeight: 32
        Layout.minimumHeight: 32
        Layout.maximumHeight: 56
        Layout.fillHeight: true
        Layout.fillWidth: true
        spacing: 8
        RowLabel {
            text: stepper.label
        }
        Rectangle {
            implicitWidth: 108
            implicitHeight: 30
            radius: 15
            color: root.controlTint
            RowLayout {
                anchors.fill: parent
                anchors.margins: 2
                spacing: 0
                RippleButton {
                    implicitWidth: 26
                    implicitHeight: 26
                    buttonRadius: 13
                    enabled: stepper.value > stepper.minimum
                    colBackground: "transparent"
                    colBackgroundHover: root.controlActive
                    colRipple: root.controlActive
                    downAction: () => stepper.stepped(-stepper.stepSize)
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "remove"
                        iconSize: 16
                        color: root.onTint
                    }
                }
                StyledText {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: stepper.display.length > 0 ? stepper.display : stepper.value + stepper.suffix
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.Medium
                    color: root.onTint
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
                RippleButton {
                    implicitWidth: 26
                    implicitHeight: 26
                    buttonRadius: 13
                    enabled: stepper.value < stepper.maximum
                    colBackground: "transparent"
                    colBackgroundHover: root.controlActive
                    colRipple: root.controlActive
                    downAction: () => stepper.stepped(stepper.stepSize)
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "add"
                        iconSize: 16
                        color: root.onTint
                    }
                }
            }
        }
    }
    component CycleChip: RowLayout {
        id: chip
        property string label: ""
        property string value: ""
        property bool available: true
        signal cycled()
        implicitHeight: 32
        Layout.minimumHeight: 32
        Layout.maximumHeight: 56
        Layout.fillHeight: true
        Layout.fillWidth: true
        spacing: 8
        RowLabel {
            text: chip.label
        }
        RippleButton {
            id: chipButton
            implicitHeight: 30
            leftPadding: 10
            rightPadding: chip.available ? 7 : 10
            buttonRadius: 15
            pointingHandCursor: chip.available
            rippleEnabled: chip.available
            colBackground: root.controlTint
            colBackgroundHover: chip.available ? root.controlActive : root.controlTint
            colRipple: root.controlActive
            downAction: () => {
                if (chip.available)
                    chip.cycled();
            }
            contentItem: RowLayout {
                spacing: 4
                StyledText {
                    id: chipValue
                    Layout.maximumWidth: 132
                    text: chip.value
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.Medium
                    color: root.onTint
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    HoverHandler { id: valueHover }
                    StyledToolTip {
                        extraVisibleCondition: false
                        alternativeVisibleCondition: valueHover.hovered && chipValue.truncated
                        text: chip.value
                    }
                }
                MaterialSymbol {
                    visible: chip.available
                    text: "swap_horiz"
                    iconSize: 14
                    color: root.onTint
                }
            }
        }
    }
    component DisplayReadout: RowLayout {
        id: readout
        property var output: ({})
        implicitHeight: 30
        Layout.minimumHeight: 30
        Layout.maximumHeight: 56
        Layout.fillHeight: true
        Layout.fillWidth: true
        spacing: 8
        RowLabel {
            text: String(readout.output.name ?? "")
        }
        StyledText {
            Layout.alignment: Qt.AlignVCenter
            text: root.outputDetail(readout.output)
            font.pixelSize: Appearance.font.pixelSize.small
            color: root.onTint
            elide: Text.ElideRight
            maximumLineCount: 1
        }
    }
    ColumnLayout {
        id: cardBody
        anchors.fill: parent
        anchors.margins: 14
        spacing: 0
        RowLayout {
            id: header
            Layout.fillWidth: true
            spacing: 10
            MaterialShapeWrappedMaterialSymbol {
                shape: root.tileShape
                text: root.icon
                iconSize: 22
                fill: 1
                padding: 9
                color: root.accentTint
                colSymbol: root.onAccentTint
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 2
                DashboardCardLabel {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: root.title
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.DemiBold
                    color: root.onTint
                    maximumLineCount: 2
                }
                StyledText {
                    id: subtitleLabel
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    visible: text.length > 0
                    text: root.subtitle
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: root.onTint
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    HoverHandler { id: subtitleHover }
                    StyledToolTip {
                        extraVisibleCondition: false
                        alternativeVisibleCondition: subtitleHover.hovered && subtitleLabel.truncated
                        text: root.subtitle
                    }
                }
            }
            RippleButton {
                implicitWidth: 30
                implicitHeight: 30
                buttonRadius: 15
                visible: root.dirty
                enabled: !PlasmaSettings.busy && !root.displayLocked
                colBackground: root.controlTint
                colBackgroundHover: root.controlActive
                colRipple: root.controlActive
                downAction: () => PlasmaSettings.resetDraft(root.domain)
                contentItem: MaterialSymbol {
                    anchors.centerIn: parent
                    text: "restart_alt"
                    iconSize: 18
                    color: root.onTint
                }
                StyledToolTip {
                    text: Translation.tr("Discard changes")
                }
            }
            RippleButton {
                implicitWidth: 30
                implicitHeight: 30
                buttonRadius: 15
                visible: root.dirty || root.errorText.length > 0
                enabled: root.dirty && !PlasmaSettings.busy && !root.displayLocked
                colBackground: Appearance.colors.colPrimary
                colBackgroundHover: Appearance.colors.colPrimaryHover
                colRipple: Appearance.colors.colPrimaryActive
                downAction: () => PlasmaSettings.apply(root.domain)
                contentItem: MaterialSymbol {
                    anchors.centerIn: parent
                    text: root.errorText.length > 0 ? "error" : "check"
                    iconSize: 18
                    color: Appearance.colors.colOnPrimary
                }
                StyledToolTip {
                    text: root.errorText.length > 0 ? root.errorText : Translation.tr("Apply changes")
                }
            }
            RippleButton {
                implicitWidth: 30
                implicitHeight: 30
                buttonRadius: 15
                colBackground: root.controlTint
                colBackgroundHover: root.controlActive
                colRipple: root.controlActive
                downAction: () => Quickshell.execDetached(["systemsettings", root.kcm])
                contentItem: MaterialSymbol {
                    anchors.centerIn: parent
                    text: "open_in_new"
                    iconSize: 18
                    color: root.onTint
                }
                StyledToolTip {
                    text: Translation.tr("Open in System Settings")
                }
            }
        }
        ColumnLayout {
            id: rows
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 12
            Layout.bottomMargin: 10
            spacing: 6
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "desktops"
                Stepper {
                    label: Translation.tr("Desktops")
                    value: root.draft.count ?? 1
                    minimum: 1
                    maximum: 32
                    onStepped: delta => root.stepCount(delta)
                }
                Stepper {
                    label: Translation.tr("Grid rows")
                    value: root.draft.rows ?? 1
                    minimum: 1
                    maximum: root.draft.count ?? 1
                    onStepped: delta => root.step("rows", delta, 1, root.draft.count ?? 1)
                }
                RowLabel {
                    text: (root.snap.desktops ?? []).join(" · ")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "keyboard"
                Stepper {
                    label: Translation.tr("Repeat delay")
                    value: root.draft.repeatDelay ?? 600
                    minimum: 100
                    maximum: 2000
                    stepSize: 50
                    suffix: " ms"
                    onStepped: delta => root.step("repeatDelay", delta, 100, 2000)
                }
                Stepper {
                    label: Translation.tr("Repeat rate")
                    value: root.draft.repeatRate ?? 25
                    minimum: 5
                    maximum: 100
                    suffix: "/s"
                    onStepped: delta => root.step("repeatRate", delta, 5, 100)
                }
                CycleChip {
                    label: Translation.tr("NumLock")
                    value: root.draft.numLock === 0 ? Translation.tr("On")
                        : root.draft.numLock === 1 ? Translation.tr("Off") : Translation.tr("Unchanged")
                    onCycled: () => root.cycle("numLock", [0, 1, 2])
                }
                CycleChip {
                    label: Translation.tr("Layout")
                    value: root.layoutLabel(root.draft.activeLayout ?? -1)
                    available: root.layouts.length > 1
                    onCycled: () => {
                        const values = root.layouts.map((item, index) => index);
                        root.cycle("activeLayout", values);
                    }
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "cursor"
                CycleChip {
                    label: Translation.tr("Pointer theme")
                    value: root.themeLabel(root.draft.theme) || Translation.tr("Unavailable")
                    available: root.themes.length > 1
                    onCycled: () => root.cycle("theme", root.themes.map(item => item.name))
                }
                Stepper {
                    label: Translation.tr("Pointer size")
                    value: root.draft.size ?? 24
                    minimum: 16
                    maximum: 96
                    stepSize: 2
                    suffix: " px"
                    onStepped: delta => root.step("size", delta, 16, 96)
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "pointer"
                CycleChip {
                    label: Translation.tr("Device")
                    value: root.pointerSelected.name ?? Translation.tr("No pointer found")
                    available: root.pointerDevices.length > 1
                    onCycled: () => {
                        const names = root.pointerDevices.map(device => device.sysName);
                        const index = names.indexOf(root.draft.device);
                        PlasmaSettings.selectPointerDevice(names[(index + 1) % names.length]);
                    }
                }
                Stepper {
                    label: Translation.tr("Acceleration")
                    value: Number(root.draft.accel ?? 0)
                    minimum: -1
                    maximum: 1
                    stepSize: 0.1
                    display: Number(root.draft.accel ?? 0).toFixed(2)
                    onStepped: delta => root.stepFloat("accel", delta, -1, 1)
                }
                CycleChip {
                    label: Translation.tr("Flat profile")
                    value: root.draft.flat ? Translation.tr("On") : Translation.tr("Off")
                    onCycled: () => root.cycle("flat", [false, true])
                }
                CycleChip {
                    label: Translation.tr("Natural scroll")
                    value: root.draft.naturalScroll ? Translation.tr("On") : Translation.tr("Off")
                    onCycled: () => root.cycle("naturalScroll", [false, true])
                }
                CycleChip {
                    label: Translation.tr("Left handed")
                    value: root.draft.leftHanded ? Translation.tr("On") : Translation.tr("Off")
                    onCycled: () => root.cycle("leftHanded", [false, true])
                }
                CycleChip {
                    label: Translation.tr("Tap to click")
                    value: root.draft.tapToClick ? Translation.tr("On") : Translation.tr("Off")
                    visible: root.isTouchpad
                    available: root.isTouchpad
                    onCycled: () => root.cycle("tapToClick", [false, true])
                }
                CycleChip {
                    label: Translation.tr("Disable while typing")
                    value: root.draft.disableWhileTyping ? Translation.tr("On") : Translation.tr("Off")
                    visible: root.isTouchpad
                    available: root.isTouchpad
                    onCycled: () => root.cycle("disableWhileTyping", [false, true])
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "effects"
                CycleChip {
                    label: Translation.tr("Blur")
                    value: root.draft.blur ? Translation.tr("On") : Translation.tr("Off")
                    onCycled: () => root.cycle("blur", [false, true])
                }
                Stepper {
                    label: Translation.tr("Animation speed")
                    value: Number(root.draft.animationSpeed ?? 1)
                    minimum: 0
                    maximum: 4
                    stepSize: 0.25
                    display: Number(root.draft.animationSpeed ?? 1).toFixed(2) + "×"
                    onStepped: delta => root.stepFloat("animationSpeed", delta, 0, 4)
                }
                CycleChip {
                    label: Translation.tr("Border size")
                    value: String(root.draft.borderSize ?? "Normal")
                    onCycled: () => root.cycle("borderSize", root.borderSizes)
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "nightLight"
                CycleChip {
                    label: Translation.tr("Night Light")
                    value: root.draft.active ? Translation.tr("On") : Translation.tr("Off")
                    available: root.snap.available !== false
                    onCycled: () => root.cycle("active", [false, true])
                }
                CycleChip {
                    label: Translation.tr("Schedule")
                    value: Translation.tr(String(root.draft.mode ?? "DarkLight"))
                    available: root.snap.available !== false
                    onCycled: () => root.cycle("mode", ["DarkLight", "Constant"])
                }
                Stepper {
                    label: Translation.tr("Night temperature")
                    value: root.draft.nightTemperature ?? 4500
                    minimum: 1000
                    maximum: 6500
                    stepSize: 100
                    suffix: " K"
                    enabled: root.snap.available !== false
                    onStepped: delta => root.step("nightTemperature", delta, 1000, 6500)
                }
                Stepper {
                    label: Translation.tr("Day temperature")
                    value: root.draft.dayTemperature ?? 6500
                    minimum: 1000
                    maximum: 6500
                    stepSize: 100
                    suffix: " K"
                    enabled: root.snap.available !== false
                    onStepped: delta => root.step("dayTemperature", delta, 1000, 6500)
                }
                RowLabel {
                    text: root.snap.running
                        ? Translation.tr("Running at %1 K").arg(root.snap.currentTemperature ?? 0)
                        : Translation.tr("Not running")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "idleLock"
                CycleChip {
                    label: Translation.tr("Autolock")
                    value: root.draft.autolock ? Translation.tr("On") : Translation.tr("Off")
                    onCycled: () => root.cycle("autolock", [true, false])
                }
                CycleChip {
                    label: Translation.tr("Lock on resume")
                    value: root.draft.lockOnResume ? Translation.tr("On") : Translation.tr("Off")
                    onCycled: () => root.cycle("lockOnResume", [true, false])
                }
                Stepper {
                    label: Translation.tr("Lock after")
                    value: root.draft.timeoutMinutes ?? 5
                    minimum: 0
                    maximum: 120
                    suffix: " min"
                    onStepped: delta => root.step("timeoutMinutes", delta, 0, 120)
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "power"
                CycleChip {
                    label: Translation.tr("Power profile")
                    value: String(root.draft.currentProfile ?? "").length > 0
                        ? String(root.draft.currentProfile)
                        : Translation.tr("Unavailable")
                    available: root.profileChoices.length > 1
                    onCycled: () => root.cycle("currentProfile", root.profileChoices)
                }
                CycleChip {
                    label: Translation.tr("AC suspend action")
                    value: root.suspendActionLabel(root.draft.acSuspendAction ?? 0)
                    onCycled: () => root.cycle("acSuspendAction", root.suspendActions)
                }
                Stepper {
                    label: Translation.tr("AC suspend after")
                    value: root.draft.acSuspendMinutes ?? 0
                    minimum: 0
                    maximum: 240
                    stepSize: 5
                    suffix: " min"
                    onStepped: delta => root.step("acSuspendMinutes", delta, 0, 240)
                }
                RowLabel {
                    text: Translation.tr("Power source: %1").arg(String(root.snap.powerState ?? "AC"))
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                visible: root.domain === "displays"
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 48
                    radius: Appearance.rounding.small
                    color: Appearance.colors.colErrorContainer
                    visible: root.displayLocked
                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: 10
                        spacing: 6
                        MaterialSymbol {
                            text: "timer"
                            iconSize: 16
                            color: Appearance.colors.colOnErrorContainer
                        }
                        StyledText {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            text: Translation.tr("Keep changes (%1 s)").arg(PlasmaSettings.rollbackSecondsLeft)
                            font.pixelSize: Appearance.font.pixelSize.small
                            font.weight: Font.Medium
                            color: Appearance.colors.colOnErrorContainer
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }
                        RippleButton {
                            implicitWidth: 60
                            implicitHeight: 28
                            buttonRadius: 14
                            enabled: !PlasmaSettings.busy
                            colBackground: Appearance.colors.colError
                            colBackgroundHover: Appearance.colors.colErrorHover
                            colRipple: Appearance.colors.colErrorActive
                            downAction: () => PlasmaSettings.confirmDisplay()
                            contentItem: RowLayout {
                                spacing: 4
                                anchors.centerIn: parent
                                MaterialSymbol {
                                    text: "check"
                                    iconSize: 14
                                    color: Appearance.colors.colOnError
                                }
                                StyledText {
                                    text: Translation.tr("Keep")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnError
                                }
                            }
                        }
                        RippleButton {
                            implicitWidth: 66
                            implicitHeight: 28
                            buttonRadius: 14
                            enabled: !PlasmaSettings.busy
                            colBackground: "transparent"
                            colBackgroundHover: Qt.rgba(
                                Appearance.colors.colOnErrorContainer.r,
                                Appearance.colors.colOnErrorContainer.g,
                                Appearance.colors.colOnErrorContainer.b, 0.12)
                            colRipple: Qt.rgba(
                                Appearance.colors.colOnErrorContainer.r,
                                Appearance.colors.colOnErrorContainer.g,
                                Appearance.colors.colOnErrorContainer.b, 0.2)
                            downAction: () => PlasmaSettings.revertDisplay()
                            contentItem: RowLayout {
                                spacing: 4
                                anchors.centerIn: parent
                                MaterialSymbol {
                                    text: "undo"
                                    iconSize: 14
                                    color: Appearance.colors.colOnErrorContainer
                                }
                                StyledText {
                                    text: Translation.tr("Revert")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnErrorContainer
                                }
                            }
                        }
                    }
                }
                CycleChip {
                    visible: !root.displayLocked
                    label: Translation.tr("Output")
                    value: root.outputLabel(root.displaySelected)
                    available: root.displayOutputs.length > 1
                    onCycled: () => root.cycleDisplayOutput()
                }
                CycleChip {
                    visible: !root.displayLocked
                    label: Translation.tr("Mode")
                    value: root.modeLabel(root.draft.modeId)
                    available: root.displayModes.length > 1
                    onCycled: () => root.cycle("modeId", root.displayModes.map(mode => mode.id))
                }
                CycleChip {
                    visible: !root.displayLocked
                    label: Translation.tr("Scale")
                    value: Number(root.draft.scale ?? 1).toFixed(2) + "×"
                    available: root.displayScales.length > 1
                    onCycled: () => root.cycle("scale", root.displayScales)
                }
                RowLabel {
                    visible: !root.displayLocked && root.displayOutputs.length === 0
                    text: Translation.tr("No outputs detected")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
                Repeater {
                    model: root.displayOutputs.length > 0 ? [] : root.outputs
                    delegate: DisplayReadout {
                        required property var modelData
                        output: modelData
                    }
                }
            }
        }
        RowLayout {
            id: footer
            Layout.fillWidth: true
            spacing: 6
            readonly property bool showError: root.errorText.length > 0 || (!PlasmaSettings.loaded && PlasmaSettings.lastError.length > 0)
            MaterialSymbol {
                Layout.alignment: Qt.AlignVCenter
                text: footer.showError ? "error" : root.dirty ? "edit" : PlasmaSettings.loaded ? "check" : "sync"
                iconSize: 14
                color: footer.showError ? Appearance.colors.colError : root.onTint
            }
            StyledText {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: root.errorText.length > 0 ? root.errorText
                    : !PlasmaSettings.loaded ? (PlasmaSettings.lastError.length > 0 ? PlasmaSettings.lastError : Translation.tr("Reading Plasma settings…"))
                    : root.dirty ? Translation.tr("Apply to save changes")
                    : Translation.tr("Matches Plasma")
                color: footer.showError ? Appearance.colors.colError : root.onTint
                font.pixelSize: Appearance.font.pixelSize.smaller
                elide: Text.ElideRight
                maximumLineCount: 1
            }
        }
    }
}
