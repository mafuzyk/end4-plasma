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
    // Match neighboring Settings controls: quiet surface, expressive semantic
    // icon, and a slightly raised control area instead of an all-over tint.
    readonly property var ink: Appearance.colors
    readonly property bool powerDomain: root.domain === "idleLock" || root.domain === "power" || root.domain === "nightLight"
    readonly property bool featured: root.domain === "desktops"
    tint: root.featured ? ink.colPrimaryContainer : ink.colLayer1
    readonly property color surface: ink.compositeUiSurface(root.color)
    readonly property color onTint: ink.readableOn(root.surface, root.featured ? ink.colOnPrimaryContainer : ink.colOnLayer1)
    readonly property color onControl: ink.readableOn(ink.compositeUiSurface(root.controlTint, root.surface), root.onTint)
    readonly property color controlTint: root.featured ? ink.colPrimaryContainerHover : ink.colLayer2
    readonly property color controlActive: root.featured ? ink.colPrimaryContainerActive : ink.colLayer2Active
    readonly property color accentTint: root.featured ? ink.colPrimary
        : root.powerDomain ? ink.colTertiary
        : root.domain === "displays" ? ink.colPrimary : ink.colSecondary
    readonly property color accentInk: root.featured ? ink.colOnPrimary
        : root.powerDomain ? ink.colOnTertiary
        : root.domain === "displays" ? ink.colOnPrimary : ink.colOnSecondary
    readonly property color onAccentTint: ink.readableOn(ink.compositeUiSurface(root.accentTint, root.surface), root.accentInk)
    readonly property int cardPadding: 16
    readonly property int controlColumns: width >= 610 * Math.max(1, Appearance.font.pixelSize.small / 14) ? 2 : 1
    readonly property bool stackControls: width < 300 * Math.max(1, Appearance.font.pixelSize.small / 14)
    objectName: "plasma-card-" + domain
    readonly property bool displayLocked: root.domain === "displays" && PlasmaSettings.pendingDisplayRollback !== null
    // Content-driven height for the scrollable settings page (Minimal /
    // Default). In the dashboard grid the tile anchors fill(), so this is only
    // used when the card is allowed to size itself.
    implicitHeight: cardBody.implicitHeight + root.cardPadding * 2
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
        wrapMode: Text.Wrap
    }

    component ControlRow: GridLayout {
        columns: root.stackControls ? 1 : 2
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.alignment: Qt.AlignTop
        columnSpacing: 10
        rowSpacing: 3
    }

    component Stepper: ControlRow {
        id: stepper
        property string label: ""
        property real value: 0
        property real minimum: 0
        property real maximum: 100
        property real stepSize: 1
        property string suffix: ""
        property string display: ""
        signal stepped(real delta)
        RowLabel { text: stepper.label }
        Rectangle {
            implicitWidth: 112
            implicitHeight: 34
            Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
            radius: Appearance.rounding.full
            color: root.controlTint
            RowLayout {
                anchors.fill: parent
                anchors.margins: 2
                spacing: 0
                RippleButton {
                    implicitWidth: 30
                    implicitHeight: 30
                    buttonRadius: 15
                    enabled: stepper.value > stepper.minimum
                    colBackground: "transparent"
                    colBackgroundHover: root.controlActive
                    colRipple: root.controlActive
                    downAction: () => stepper.stepped(-stepper.stepSize)
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "remove"
                        iconSize: 16
                        color: root.onControl
                    }
                }
                StyledText {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: stepper.display.length > 0 ? stepper.display : stepper.value + stepper.suffix
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.Medium
                    color: root.onControl
                }
                RippleButton {
                    implicitWidth: 30
                    implicitHeight: 30
                    buttonRadius: 15
                    enabled: stepper.value < stepper.maximum
                    colBackground: "transparent"
                    colBackgroundHover: root.controlActive
                    colRipple: root.controlActive
                    downAction: () => stepper.stepped(stepper.stepSize)
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "add"
                        iconSize: 16
                        color: root.onControl
                    }
                }
            }
        }
    }

    component CycleChip: ControlRow {
        id: chip
        property string label: ""
        property string value: ""
        property bool available: true
        signal cycled()
        RowLabel { text: chip.label }
        RippleButton {
            id: chipButton
            Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
            Layout.maximumWidth: root.stackControls ? chip.width : Math.floor(chip.width * 0.60)
            Layout.minimumWidth: 36
            implicitHeight: Math.max(34, chipContent.implicitHeight + 12)
            leftPadding: 10
            rightPadding: 10
            buttonRadius: Appearance.rounding.full
            pointingHandCursor: chip.available
            activeFocusOnTab: chip.available
            rippleEnabled: chip.available
            Accessible.name: chip.label
            colBackground: root.controlTint
            colBackgroundHover: chip.available ? root.controlActive : root.controlTint
            colRipple: root.controlActive
            downAction: () => { if (chip.available) chip.cycled(); }
            contentItem: RowLayout {
                id: chipContent
                spacing: 6
                StyledText {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: chip.value
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.Medium
                    color: root.onControl
                    wrapMode: Text.Wrap
                }
                MaterialSymbol {
                    visible: chip.available
                    text: "swap_horiz"
                    iconSize: 16
                    color: root.onControl
                }
            }
        }
    }

    component ToggleRow: ControlRow {
        id: toggle
        property string label: ""
        property bool checked: false
        property bool available: true
        signal toggled(bool value)
        RowLabel { text: toggle.label }
        StyledSwitch {
            Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
            Layout.preferredHeight: 34
            scale: 0.9
            enabled: toggle.available
            Accessible.name: toggle.label
            checked: toggle.checked
            onToggled: toggle.toggled(checked)
        }
    }

    component DisplayReadout: ControlRow {
        id: readout
        property var output: ({})
        Layout.columnSpan: root.controlColumns
        RowLabel { text: String(readout.output.name ?? "") }
        RowLabel {
            text: root.outputDetail(readout.output)
            font.pixelSize: Appearance.font.pixelSize.smaller
        }
    }

    component DomainControls: GridLayout {
        columns: root.controlColumns
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignTop
        columnSpacing: 20
        rowSpacing: 8
    }
    ColumnLayout {
        id: cardBody
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: root.cardPadding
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
                StyledText {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: root.title
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.DemiBold
                    color: root.onTint
                    wrapMode: Text.Wrap
                }
                StyledText {
                    id: subtitleLabel
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    visible: text.length > 0
                    text: root.subtitle
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: root.onTint
                    wrapMode: Text.Wrap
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
                    color: root.onControl
                }
                StyledToolTip {
                    text: Translation.tr("Open in System Settings")
                }
            }
        }
        ColumnLayout {
            id: rows
            Layout.fillWidth: true
            Layout.topMargin: 12
            Layout.bottomMargin: 10
            spacing: 6
            DomainControls {
                visible: root.domain === "desktops"
                GridLayout {
                    Layout.columnSpan: root.controlColumns
                    Layout.fillWidth: true
                    columns: root.controlColumns
                    columnSpacing: 24
                    rowSpacing: 10
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        spacing: 8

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
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.maximumWidth: 360
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 6

                        GridLayout {
                            Layout.fillWidth: true
                            columns: Math.max(1, Math.ceil(Math.min(32, Number(root.draft.count ?? 1))
                                / Math.max(1, Number(root.draft.rows ?? 1))))
                            columnSpacing: columns > 12 ? 2 : 4
                            rowSpacing: 4

                            Repeater {
                                model: Math.min(32, Math.max(1, Number(root.draft.count ?? 1)))
                                delegate: Rectangle {
                                    required property int index
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 20
                                    Layout.minimumWidth: 0
                                    radius: 5
                                    color: index === 0 ? root.accentTint : root.controlTint
                                    border.width: 1
                                    border.color: Appearance.colors.colOutlineVariant
                                }
                            }
                        }
                        RowLabel {
                            visible: text.length > 0
                            text: (root.snap.desktops ?? []).join(" · ")
                            font.pixelSize: Appearance.font.pixelSize.smaller
                        }
                    }
                }
            }
            DomainControls {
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
            DomainControls {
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
            DomainControls {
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
                ToggleRow {
                    label: Translation.tr("Flat profile")
                    checked: !!root.draft.flat
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "flat", value)
                }
                ToggleRow {
                    label: Translation.tr("Natural scroll")
                    checked: !!root.draft.naturalScroll
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "naturalScroll", value)
                }
                ToggleRow {
                    label: Translation.tr("Left handed")
                    checked: !!root.draft.leftHanded
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "leftHanded", value)
                }
                ToggleRow {
                    label: Translation.tr("Tap to click")
                    checked: !!root.draft.tapToClick
                    visible: root.isTouchpad
                    available: root.isTouchpad
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "tapToClick", value)
                }
                ToggleRow {
                    label: Translation.tr("Disable while typing")
                    checked: !!root.draft.disableWhileTyping
                    visible: root.isTouchpad
                    available: root.isTouchpad
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "disableWhileTyping", value)
                }
            }
            DomainControls {
                visible: root.domain === "effects"
                ToggleRow {
                    label: Translation.tr("Blur")
                    checked: !!root.draft.blur
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "blur", value)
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
            DomainControls {
                visible: root.domain === "nightLight"
                ToggleRow {
                    label: Translation.tr("Night Light")
                    checked: !!root.draft.active
                    available: root.snap.available !== false
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "active", value)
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
                    Layout.columnSpan: root.controlColumns
                    text: root.snap.running
                        ? Translation.tr("Running at %1 K").arg(root.snap.currentTemperature ?? 0)
                        : Translation.tr("Not running")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
            }
            DomainControls {
                visible: root.domain === "idleLock"
                ToggleRow {
                    label: Translation.tr("Autolock")
                    checked: !!root.draft.autolock
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "autolock", value)
                }
                ToggleRow {
                    label: Translation.tr("Lock on resume")
                    checked: !!root.draft.lockOnResume
                    onToggled: value => PlasmaSettings.setDraft(root.domain, "lockOnResume", value)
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
            DomainControls {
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
                    Layout.columnSpan: root.controlColumns
                    text: Translation.tr("Power source: %1").arg(String(root.snap.powerState ?? "AC"))
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
            }
            DomainControls {
                visible: root.domain === "displays"
                Rectangle {
                    Layout.fillWidth: true
                    Layout.columnSpan: root.controlColumns
                    implicitHeight: confirmBody.implicitHeight + 20
                    radius: Appearance.rounding.small
                    color: Appearance.colors.colErrorContainer
                    visible: root.displayLocked
                    GridLayout {
                        id: confirmBody
                        anchors.fill: parent
                        anchors.margins: 10
                        columns: root.width < 440 ? 2 : 4
                        columnSpacing: 6
                        rowSpacing: 6
                        MaterialSymbol {
                            Layout.alignment: Qt.AlignVCenter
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
                            wrapMode: Text.Wrap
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
                    Layout.columnSpan: root.controlColumns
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
        GridLayout {
            id: footer
            columns: root.stackControls ? 2 : 3
            Layout.fillWidth: true
            columnSpacing: 6
            rowSpacing: 6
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
                wrapMode: Text.Wrap
            }
            RowLayout {
                Layout.columnSpan: root.stackControls ? 2 : 1
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                spacing: 6
                visible: root.dirty || root.errorText.length > 0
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
                        color: root.onControl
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
            }
        }
    }
}
