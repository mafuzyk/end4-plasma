/*
    SPDX-FileCopyrightText: 2014 Aleix Pol Gonzalez <aleixpol@blue-systems.com>
    SPDX-FileCopyrightText: 2026 Kristen McWilliam <kristen@kde.org>

    SPDX-License-Identifier: GPL-2.0-or-later
*/

pragma ComponentBehavior: Bound

import QtQml
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects

import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.private.accessibility
import org.kde.plasma.workspace.components as PW
import org.kde.plasma.workspace.keyboardlayout as Keyboards
import org.kde.plasma.private.keyboardindicator as KeyboardIndicator
import org.kde.kirigami as Kirigami
import org.kde.kscreenlocker as ScreenLocker
import org.kde.ki18n

import org.kde.plasma.private.sessions
import org.kde.breeze.components

Item {
    id: lockScreenUi

    // If we're using software rendering, draw outlines instead of shadows
    // See https://bugs.kde.org/show_bug.cgi?id=398317
    readonly property bool softwareRendering: GraphicsInfo.api === GraphicsInfo.Software
    // Whether we expect a given authenticator to prompt for a credential at all.
    // This is a shortcut around the NoPasswordUnlock.qml screen when dealing with prompt-less authenticators.
    property bool expectingPrompt: false // this is set for real when an authenticator is selected
    // <!* Whether we are expected to visualize the prompt message for the authenticator *>
    property bool showPrompt: false // this is set for real when an authenticator is selected

    function handleMessage(msg) {
        if (!msg) {
            return;
        }
        if (!root.notification) {
            root.notification += msg;
        } else if (root.notification.includes(msg)) {
            root.notificationRepeated();
        } else {
            root.notification += "\n" + msg
        }
        lockScreenRoot.uiVisible = true
    }

    property string pendingPassword

    // --- end4 cluster wiring (display only; authenticator untouched) ---
    // Test-only visual state hook (default off): "error" |
    // "authenticating" paints the single message line / field face
    // for harness screenshots. It never calls respond/startLogin,
    // never touches pendingPassword or authenticator state.
    readonly property string testState: End4Palette.testState
    readonly property bool geometryLogging: End4Palette.geometryEnabled
    readonly property string outputName: Screen.name ? Screen.name : ""
    property bool claimedPrimaryScreen: false
    readonly property bool isPrimaryScreen: {
        if (outputName.length === 0)
            return true;
        if (End4Palette.primaryScreenName.length > 0)
            return outputName === End4Palette.primaryScreenName;
        return claimedPrimaryScreen;
    }
    readonly property bool narrow: lockScreenRoot.width < End4Tokens.narrowWidth
    readonly property bool shortScreen: lockScreenRoot.height < End4Tokens.shortHeight
    readonly property bool vkVisible: Keyboards.KWinVirtualKeyboard.visible
    // IC3: KWinVirtualKeyboard exposes no panel height in 6.8; shift
    // the cluster up by a fixed panel estimate while it is visible.
    readonly property int clusterBottomMargin: Kirigami.Units.gridUnit * 1.8
        + (vkVisible ? Kirigami.Units.gridUnit * 12 : 0)
    readonly property bool hasMediaPlayer: mediaLoader.item !== null && mediaLoader.item.hasTrack

    function disableRevealAction() {
        // IC4: stock PasswordField shows a reveal-password action
        // when KAuthorized allows it (observed enabled under the
        // testing greeter). The end4 design does not expose it;
        // disabling the action hides it without touching the
        // password binding or showPassword state (stays masked).
        try {
            var actions = mainBlock.mainPasswordBox.rightActions;
            var before = actions && actions.length > 0 ? String(actions[0].enabled) : "no-actions";
            if (actions) {
                for (var i = 0; i < actions.length; i++)
                    actions[i].enabled = false;
            }
            var after = actions && actions.length > 0 ? String(actions[0].enabled) : "no-actions";
            console.log("END4IC4 revealPasswordEnabledBefore=" + before + " after=" + after);
        } catch (e) {
            console.log("END4IC4 revealPassword check failed", e);
        }
    }

    function hideFailableLabels(item) {
        var hiddenCount = 0;
        var stack = [item];
        while (stack.length > 0) {
            var current = stack.pop();
            var children = current.children || [];
            for (var i = 0; i < children.length; i++) {
                var child = children[i];
                var kind = undefined;
                try { kind = child.kind; } catch (e) { }
                try {
                    if (child.font && child.font.italic === true) {
                        // Reserve two-line message height so the
                        // field never shifts when text appears.
                        child.Layout.minimumHeight = Kirigami.Units.gridUnit * 2.7;
                    }
                } catch (e) { }
                if (kind === ScreenLocker.Authenticator.Fingerprint
                        || kind === ScreenLocker.Authenticator.Smartcard) {
                    // Stock FailableLabel duplicates the hint below the
                    // field; the single message line above the cluster
                    // renders it instead (spec 4.3 point 5).
                    child.visible = false;
                    hiddenCount++;
                }
                stack.push(child);
            }
        }
        if (geometryLogging)
            console.log("END4HIDE failableLabels hidden count=" + hiddenCount);
    }

    function findMessageLine(item) {
        // Stock SessionManagementScreen has no message-line alias;
        // the notification label is its only italic centered label.
        var stack = [item];
        while (stack.length > 0) {
            var current = stack.pop();
            var children = current.children || [];
            for (var i = 0; i < children.length; i++) {
                var child = children[i];
                try {
                    if (child.font && child.font.italic === true
                            && child.horizontalAlignment === Text.AlignHCenter)
                        return child;
                } catch (e) { }
                stack.push(child);
            }
        }
        return null;
    }

    function rectString(item, label) {
        if (!item)
            return label + "=null";
        var origin = item.mapToItem(null, 0, 0);
        return label + "=" + Math.round(origin.x) + "," + Math.round(origin.y)
            + "," + Math.round(item.width) + "x" + Math.round(item.height)
            + (item.visible ? "" : "(hidden)");
    }

    function logGeometry() {
        var reveal = "unknown";
        try {
            var actions = mainBlock.mainPasswordBox.rightActions;
            reveal = actions && actions.length > 0 ? String(actions[0].enabled) : "no-actions";
        } catch (e) {
            reveal = "error";
        }
        console.log("END4GEOM screen=" + outputName
            + " size=" + lockScreenRoot.width + "x" + lockScreenRoot.height
            + " primary=" + isPrimaryScreen + " narrow=" + narrow
            + " short=" + shortScreen + " vkVisible=" + vkVisible
            + " testState=" + (testState.length > 0 ? testState : "none")
            + " snapshot=" + End4Palette.source + "/" + End4Palette.snapshotFresh
            + " blurred=" + End4Palette.blurredUrl + " failed=" + End4Palette.blurredFailed
            + " revealPasswordEnabled=" + reveal
            + " " + rectString(clusterHost, "clusterHost")
            + " " + rectString(mainIsland, "mainIsland")
            + " " + rectString(leftIsland, "leftIsland")
            + " " + rectString(rightIsland, "rightIsland")
            + " " + rectString(auxSlot, "aux")
            + " " + rectString(clock, "clock")
            + " " + rectString(virtualKeyboardButton, "vkChip")
            + " " + rectString(findMessageLine(mainBlock), "messageLine")
            + " " + rectString(lockedLabel, "lockedLabel"));
    }

    Timer {
        interval: 5000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: End4Palette.loadSnapshot()
    }

    onTestStateChanged: {
        if (testState.length > 0)
            wakeTimer.start();
    }

    onGeometryLoggingChanged: {
        if (geometryLogging) {
            geometryTimer.start();
            logTimer.start();
        }
    }

    Timer {
        interval: 800
        running: true
        onTriggered: {
            if (End4Palette.primaryScreenName.length === 0 && outputName.length > 0)
                claimedPrimaryScreen = End4Palette.claimPrimary(outputName);
        }
    }

    Component.onCompleted: {
        console.log("END4SCREEN name=" + outputName + " size=" + lockScreenRoot.width + "x" + lockScreenRoot.height
                    + " snapshotPrimary=" + End4Palette.primaryScreenName);
        if (testState.length > 0)
            wakeTimer.start();
        if (geometryLogging) {
            geometryTimer.start();
            logTimer.start();
        }
    }

    Timer {
        id: wakeTimer
        interval: 400
        onTriggered: lockScreenRoot.uiVisible = true
    }

    Timer {
        id: geometryTimer
        interval: 300
        onTriggered: lockScreenUi.logGeometry()
    }

    Timer {
        id: logTimer
        interval: 1000
        repeat: true
        onTriggered: lockScreenUi.logGeometry()
    }

    Kirigami.Theme.inherit: false
    Kirigami.Theme.colorSet: Kirigami.Theme.Complementary

    Connections {
        target: authenticator
        function onFailed(kind) {
            if (kind != 0) { // if this is coming from the noninteractive authenticators
                return;
            }
            const msg = i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:status", "Unlocking failed");
            lockScreenUi.handleMessage(msg);
            root.clearPassword();
            authenticator.startAuthenticating();
            notificationRemoveTimer.restart();
            rejectPasswordAnimation.start();
        }

        function onSucceeded() {
            // This is important. It stops the all pending authentication processes, preventing timeouts etc.
            authenticator.stopAuthenticating()

            if (!lockScreenUi.expectingPrompt) {
                Qt.quit()
            }
            if (authenticator.hadPrompt) {
                Qt.quit();
            } else {
                mainStack.replace(null, Qt.resolvedUrl("NoPasswordUnlock.qml"),
                    {
                        userListModel: users
                    },
                    StackView.Immediate,
                );
                mainStack.forceActiveFocus();
            }
        }

        function onInfoMessageChanged() {
            lockScreenUi.handleMessage(authenticator.infoMessage);
        }

        function onErrorMessageChanged() {
            lockScreenUi.handleMessage(authenticator.errorMessage);
        }

        function onPromptChanged() {
            lockScreenUi.handleMessage(authenticator.prompt);
        }
        function onPromptForSecretChanged() {
            mainBlock.showPassword = false;
            mainBlock.mainPasswordBox.forceActiveFocus();
            if (lockScreenUi.showPrompt) {
                lockScreenUi.handleMessage(authenticator.promptForSecret);
            }
        }
    }

    SessionManagement {
        id: sessionManagement
    }

    AccessibilityStatus {
        id: accessibilityStatus
    }

    KeyboardIndicator.KeyState {
        id: capsLockState
        key: Qt.Key_CapsLock
    }

    Connections {
        target: sessionManagement
        function onAboutToSuspend() {
            root.clearPassword();
        }
    }

    RejectPasswordAnimation {
        id: rejectPasswordAnimation
        target: mainBlock
    }

    MouseArea {
        id: lockScreenRoot

        property bool uiVisible: false
        property bool seenPositionChange: false
        property bool blockUI: containsMouse && (mainStack.depth > 1 || mainBlock.mainPasswordBox.text.length > 0 || Keyboards.KWinVirtualKeyboard.visible)

        x: parent.x
        y: parent.y
        width: parent.width
        height: parent.height
        hoverEnabled: true
        cursorShape: uiVisible ? Qt.ArrowCursor : Qt.BlankCursor
        drag.filterChildren: true
        onPressed: uiVisible = true;
        onPositionChanged: {
            uiVisible = seenPositionChange;
            seenPositionChange = true;
        }
        onUiVisibleChanged: {
            if (uiVisible) {
                Window.window.requestActivate();
            }

            if (blockUI) {
                fadeoutTimer.running = false;
            } else if (uiVisible) {
                fadeoutTimer.restart();
            }
            if (uiVisible) {
                authenticator.startAuthenticating();
            } else {
                authenticator.stopAuthenticating();
            }
        }

        Timer { // heart beat keeping the backend active for as long as we are in visible state
            interval: 1000
            running: !authenticator.unlocked && parent.uiVisible
            repeat: true
            onTriggered: authenticator.startAuthenticating()
        }

        onBlockUIChanged: {
            if (blockUI) {
                fadeoutTimer.running = false;
                uiVisible = true;
            } else {
                fadeoutTimer.restart();
            }
        }
        ScreenLocker.ActiveScreenMonitor {
            id: activeScreenMonitor
            lockscreenState: ScreenLocker.LockscreenState
            window: lockScreenRoot.Window.window
            onActiveChanged: {
                if(!active) {
                    lockScreenRoot.uiVisible = false;
                }
            }
        }
        Keys.onEscapePressed: {
            // If the escape key is pressed, kscreenlocker will turn off the screen.
            // We do not want to show the password prompt in this case.
            if (uiVisible) {
                uiVisible = false;
                if (Keyboards.KWinVirtualKeyboard.visible) {
                    Keyboards.KWinVirtualKeyboard.active = false;
                }
                root.clearPassword();
            }
        }
        Keys.onPressed: event => {
            uiVisible = true;
            event.accepted = false;
        }
        Timer {
            id: fadeoutTimer
            interval: 10000
            onTriggered: {
                if (!lockScreenRoot.blockUI) {
                    mainBlock.mainPasswordBox.showPassword = false;
                    lockScreenRoot.uiVisible = false;
                }
            }
        }
        Timer {
            id: notificationRemoveTimer
            interval: 3000
            onTriggered: root.notification = ""
        }

        PropertyAnimation {
            id: launchAnimation
            target: lockScreenRoot
            property: "opacity"
            from: 0
            to: 1
            duration: Kirigami.Units.veryLongDuration * 2
        }

        Component.onCompleted: launchAnimation.start();

        WallpaperFader {
            anchors.fill: parent
            state: lockScreenRoot.uiVisible ? "on" : "off"
            mainStack: mainStack
            footer: footer
            clock: clock
            alwaysShowClock: config.alwaysShowClock && !config.hideClockWhenIdle

            Component.onCompleted: {
                source = wallpaper
                End4Palette.wallpaper = wallpaper // end4 seam: wallpaper/palette reader (End4Palette.qml)
            }
        }

        // Use the active preset raster while the derivative is missing or
        // decoding; otherwise keep the greeter's stock wallpaper fallback.
        Image {
            anchors.fill: parent
            asynchronous: true
            fillMode: Image.PreserveAspectCrop
            source: blurredWallpaper.status === Image.Ready ? "" : End4Palette.sharpUrl
            sourceSize.width: width * Screen.devicePixelRatio
            sourceSize.height: height * Screen.devicePixelRatio
            visible: status === Image.Ready && blurredWallpaper.status !== Image.Ready
        }

        Image {
            id: blurredWallpaper
            anchors.fill: parent
            asynchronous: true
            fillMode: Image.PreserveAspectCrop
            source: End4Palette.blurredUrl
            sourceSize.width: width * Screen.devicePixelRatio
            sourceSize.height: height * Screen.devicePixelRatio
            visible: status === Image.Ready
            onStatusChanged: End4Palette.blurredFailed = status === Image.Error
        }

        Rectangle {
            anchors.fill: parent
            color: End4Tokens.scrimColor
            opacity: End4Tokens.scrimOpacity
        }

        Rectangle {
            anchors { top: parent.top; left: parent.left; right: parent.right }
            height: parent.height * 0.35
            gradient: Gradient {
                GradientStop { position: 0.0; color: Qt.rgba(End4Tokens.scrimTop.r, End4Tokens.scrimTop.g, End4Tokens.scrimTop.b, End4Tokens.scrimTopAlpha) }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
            height: parent.height * 0.45
            gradient: Gradient {
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 1.0; color: Qt.rgba(End4Tokens.scrimBottom.r, End4Tokens.scrimBottom.g, End4Tokens.scrimBottom.b, End4Tokens.scrimBottomAlpha) }
            }
        }

        DropShadow {
            id: clockShadow
            anchors.fill: clock
            source: clock
            visible: !lockScreenUi.softwareRendering && config.alwaysShowClock && lockScreenUi.isPrimaryScreen
            radius: 7
            verticalOffset: 0.8
            samples: 15
            spread: 0.2
            color : End4Tokens.clockShadowColor // end4 seam: stock value Qt.rgba(0,0,0,0.7)
            opacity: lockScreenRoot.uiVisible ? 0 : 1
            Behavior on opacity {
                OpacityAnimator {
                    duration: Kirigami.Units.veryLongDuration * 2
                    easing.type: Easing.InOutQuad
                }
            }
        }

        Clock {
            id: clock
            property Item shadow: clockShadow
            visible: config.alwaysShowClock && lockScreenUi.isPrimaryScreen
            anchors {
                horizontalCenter: parent.horizontalCenter
                top: parent.top
                topMargin: lockScreenUi.shortScreen ? Kirigami.Units.gridUnit * 1.1 : Kirigami.Units.gridUnit * 2
            }
            Layout.alignment: Qt.AlignBaseline
        }

        // Secondary screens: wallpaper + scrim + Locked only (IC2).
        PlasmaComponents3.Label {
            id: lockedLabel
            anchors {
                horizontalCenter: parent.horizontalCenter
                bottom: parent.bottom
                bottomMargin: lockScreenUi.clusterBottomMargin + Kirigami.Units.gridUnit
            }
            visible: !lockScreenUi.isPrimaryScreen
            text: i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:status", "Locked")
            textFormat: Text.PlainText
            color: End4Tokens.onSurface
            font.pixelSize: (Kirigami.Units.fontSize * 1.1) | 0
        }

        ListModel {
            id: users

            Component.onCompleted: {
                users.append({
                    name: kscreenlocker_userName,
                    realName: kscreenlocker_userName,
                    icon: kscreenlocker_userImage !== ""
                          ? "file://" + kscreenlocker_userImage.split("/").map(encodeURIComponent).join("/")
                          : "",
                })
            }
        }

        Connections {
            target: authenticator
            function onPamTimeoutChanged(): void {
                if (!authenticator.pamTimeout && lockScreenUi.pendingPassword.length > 0) {
                    authenticator.respond(lockScreenUi.pendingPassword);
                    lockScreenUi.pendingPassword = "";
                    mainBlock.enabled = true;
                }
            }
        }

        // Bottom glass cluster host (spec 4.3). Height is the stock
        // prompts content height; the field row sits at its bottom
        // inside mainIsland, message line above it in the fork.
        Item {
            id: clusterHost
            anchors {
                left: parent.left
                right: parent.right
                bottom: parent.bottom
                bottomMargin: lockScreenUi.clusterBottomMargin
            }
            height: Kirigami.Units.gridUnit * 13
            visible: lockScreenUi.isPrimaryScreen
            opacity: 0
            Behavior on opacity {
                NumberAnimation {
                    duration: Kirigami.Units.veryLongDuration
                    easing.type: Easing.OutQuad
                }
            }
            Component.onCompleted: opacity = 1

            // Main island glass behind the stock password row.
            Rectangle {
                id: mainIsland
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    bottom: parent.bottom
                }
                width: mainBlock.mainPasswordBox.parent
                    ? mainBlock.mainPasswordBox.parent.width + End4Tokens.islandPadding * 2
                    : Kirigami.Units.gridUnit * 20
                height: mainBlock.mainPasswordBox.height + End4Tokens.islandPadding * 2
                radius: End4Tokens.islandRadius
                color: Qt.rgba(End4Tokens.surface.r, End4Tokens.surface.g, End4Tokens.surface.b, End4Tokens.surfaceAlpha)
                border.width: 1
                border.color: Qt.rgba(End4Tokens.borderOnGlass.r, End4Tokens.borderOnGlass.g, End4Tokens.borderOnGlass.b, End4Tokens.borderOnGlassAlpha)
                opacity: mainStack.opacity
            }

            // Left island: identity XOR live media (spec 4.1).
            Rectangle {
                id: leftIsland
                anchors {
                    right: mainIsland.left
                    rightMargin: Kirigami.Units.smallSpacing * 2
                    top: mainIsland.top
                    bottom: mainIsland.bottom
                }
                width: Math.min(leftRow.implicitWidth + End4Tokens.islandPadding * 2,
                                Math.max(0, mainIsland.x - anchors.rightMargin - Kirigami.Units.largeSpacing))
                radius: End4Tokens.islandRadius
                color: Qt.rgba(End4Tokens.surface.r, End4Tokens.surface.g, End4Tokens.surface.b, End4Tokens.surfaceAlpha)
                border.width: 1
                border.color: Qt.rgba(End4Tokens.borderOnGlass.r, End4Tokens.borderOnGlass.g, End4Tokens.borderOnGlass.b, End4Tokens.borderOnGlassAlpha)
                opacity: mainStack.opacity

                RowLayout {
                    id: leftRow
                    anchors.fill: parent
                    anchors.margins: End4Tokens.islandPadding
                    spacing: Kirigami.Units.largeSpacing

                    Loader {
                        id: mediaLoader
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.alignment: Qt.AlignVCenter
                        active: config.showMediaControls && lockScreenUi.isPrimaryScreen
                        source: "End4MediaControls.qml"
                    }

                    RowLayout {
                        id: identityRow
                        Layout.alignment: Qt.AlignVCenter
                        spacing: Kirigami.Units.smallSpacing
                        visible: !lockScreenUi.hasMediaPlayer

                        End4RoundArt {
                            objectName: "end4RoundAvatar"
                            Layout.preferredWidth: End4Tokens.controlSize
                            Layout.preferredHeight: Layout.preferredWidth
                            Layout.alignment: Qt.AlignVCenter
                            fallbackIcon: "user-identity"
                            source: kscreenlocker_userImage !== ""
                                ? "file://" + kscreenlocker_userImage.split("/").map(encodeURIComponent).join("/")
                                : ""
                        }

                        PlasmaComponents3.Label {
                            Layout.alignment: Qt.AlignVCenter
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            text: kscreenlocker_userName
                            textFormat: Text.PlainText
                            color: End4Tokens.islandInk
                            font.pixelSize: (Kirigami.Units.fontSize * 1.22) | 0
                            font.weight: 550
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            Accessible.name: kscreenlocker_userName
                        }
                    }

                    Rectangle {
                        Layout.preferredWidth: 1
                        Layout.fillHeight: true
                        Layout.alignment: Qt.AlignVCenter
                        color: Qt.rgba(End4Tokens.borderOnGlass.r, End4Tokens.borderOnGlass.g, End4Tokens.borderOnGlass.b, End4Tokens.borderOnGlassAlpha)
                        visible: layoutChip.hasLayout && !lockScreenUi.narrow
                    }

                    End4LayoutChip {
                        id: layoutChip
                        Layout.alignment: Qt.AlignVCenter
                        narrow: lockScreenUi.narrow
                        visible: hasLayout && !lockScreenUi.narrow
                    }
                }
            }

            // Right island: battery + stock gated Sleep/Hibernate/
            // Switch-user chips (same handlers/gates as stock).
            Rectangle {
                id: rightIsland
                anchors {
                    left: mainIsland.right
                    leftMargin: Kirigami.Units.smallSpacing * 2
                    top: mainIsland.top
                    bottom: mainIsland.bottom
                }
                width: rightRow.implicitWidth + End4Tokens.islandPadding * 2
                radius: End4Tokens.islandRadius
                color: Qt.rgba(End4Tokens.surface.r, End4Tokens.surface.g, End4Tokens.surface.b, End4Tokens.surfaceAlpha)
                border.width: 1
                border.color: Qt.rgba(End4Tokens.borderOnGlass.r, End4Tokens.borderOnGlass.g, End4Tokens.borderOnGlass.b, End4Tokens.borderOnGlassAlpha)
                opacity: mainStack.opacity
                visible: lockScreenUi.isPrimaryScreen
                         && (!lockScreenUi.vkVisible || batteryChip.hasBattery || sessionManagement.canSuspend
                             || sessionManagement.canHibernate || sessionManagement.canSwitchUser)

                RowLayout {
                    id: rightRow
                    anchors.fill: parent
                    anchors.margins: End4Tokens.islandPadding
                    spacing: Kirigami.Units.smallSpacing

                    End4PillButton {
                        id: virtualKeyboardButton
                        focusPolicy: Qt.TabFocus
                        Accessible.name: i18ndc("plasma_shell_org.kde.plasma.desktop", "Button to show/hide virtual keyboard", "Virtual Keyboard")
                        icon.name: "input-keyboard-virtual-off"
                        visible: !lockScreenUi.vkVisible
                        onClicked: {
                            mainBlock.mainPasswordBox.forceActiveFocus();
                            Keyboards.KWinVirtualKeyboard.forceActivate();
                        }
                    }

                    End4BatteryChip {
                        id: batteryChip
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Rectangle {
                        Layout.preferredWidth: 1
                        Layout.fillHeight: true
                        Layout.alignment: Qt.AlignVCenter
                        color: Qt.rgba(End4Tokens.borderOnGlass.r, End4Tokens.borderOnGlass.g, End4Tokens.borderOnGlass.b, End4Tokens.borderOnGlassAlpha)
                        visible: batteryChip.hasBattery
                                 && (sessionManagement.canSuspend || sessionManagement.canHibernate || sessionManagement.canSwitchUser)
                    }

                    End4PillButton {
                        Layout.alignment: Qt.AlignHCenter | Qt.AlignVCenter
                        text: lockScreenUi.narrow ? "" : accessibleLabel
                        Accessible.name: accessibleLabel
                        readonly property string accessibleLabel: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button", "Slee&p")
                        icon.name: "system-suspend"
                        onClicked: sessionManagement.suspend()
                        visible: sessionManagement.canSuspend
                        enabled: !authenticator.pamTimeout && lockScreenUi.testState !== "authenticating"
                    }

                    End4PillButton {
                        Layout.alignment: Qt.AlignHCenter | Qt.AlignVCenter
                        text: lockScreenUi.narrow ? "" : accessibleLabel
                        Accessible.name: accessibleLabel
                        readonly property string accessibleLabel: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button", "&Hibernate")
                        icon.name: "system-suspend-hibernate"
                        onClicked: sessionManagement.hibernate()
                        visible: sessionManagement.canHibernate
                        enabled: !authenticator.pamTimeout && lockScreenUi.testState !== "authenticating"
                    }

                    End4PillButton {
                        Layout.alignment: Qt.AlignHCenter | Qt.AlignVCenter
                        text: lockScreenUi.narrow ? "" : accessibleLabel
                        Accessible.name: accessibleLabel
                        readonly property string accessibleLabel: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button", "Switch &User")
                        icon.name: "system-switch-user"
                        onClicked: {
                            sessionManagement.switchUser();
                        }
                        visible: sessionManagement.canSwitchUser
                        enabled: !authenticator.pamTimeout && lockScreenUi.testState !== "authenticating"
                    }
                }
            }
        // One auxiliary card, bottom-right (XOR arbitration inside).
        End4AuxSlot {
            id: auxSlot
            anchors {
                right: parent.right
                rightMargin: lockScreenRoot.width > 2000 ? Kirigami.Units.gridUnit * 2.6 : Kirigami.Units.gridUnit * 1.8
                bottom: mainIsland.top
                bottomMargin: Kirigami.Units.gridUnit * 0.9
            }
            hasMedia: lockScreenUi.hasMediaPlayer
            suppressForSize: lockScreenUi.narrow || !lockScreenUi.isPrimaryScreen
            opacity: mainStack.opacity
        }
        }

        StackView {
            id: mainStack
            anchors {
                horizontalCenter: clusterHost.horizontalCenter
                bottom: clusterHost.bottom
            }
            width: Math.min(lockScreenRoot.width - Kirigami.Units.gridUnit * 2, Kirigami.Units.gridUnit * 22)
            // Stock prompts column starts at verticalCenter: height
            // is 2x the reserved message+field content so the field
            // row lands at the cluster bottom inside mainIsland.
            height: Kirigami.Units.gridUnit * 13
            focus: true //StackView is an implicit focus scope, so we need to give this focus so the item inside will have it

            // this isn't implicit, otherwise items still get processed for the scenegraph
            visible: opacity > 0 && lockScreenUi.isPrimaryScreen

            initialItem: MainBlock {
                id: mainBlock
                lockScreenUiVisible: lockScreenRoot.uiVisible

                showUserList: userList.y + mainStack.y > 0

                StackView.onStatusChanged: {
                    // prepare for presenting again to the user
                    if (StackView.status === StackView.Activating) {
                        mainPasswordBox.clear();
                        mainPasswordBox.focus = true;
                        root.notification = "";
                    }
                }
                userListModel: users

                Component.onCompleted: {
                    lockScreenUi.hideFailableLabels(mainBlock);
                    lockScreenUi.disableRevealAction();
                }

                inputError: lockScreenUi.testState === "error"
                            || root.notification.includes(i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:status", "Unlocking failed"))

                actionItemsVisible: false

                actionItems: [
                    ActionButton {
                        Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                        text: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button", "Slee&p")
                        icon.name: "system-suspend"
                        onClicked: sessionManagement.suspend()
                        visible: sessionManagement.canSuspend
                    },
                    ActionButton {
                        Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                        text: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button", "&Hibernate")
                        icon.name: "system-suspend-hibernate"
                        onClicked: sessionManagement.hibernate()
                        visible: sessionManagement.canHibernate
                    },
                    ActionButton {
                        Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                        text: i18ndc("plasma_shell_org.kde.plasma.desktop", "@action:button", "Switch &User")
                        icon.name: "system-switch-user"
                        onClicked: {
                            sessionManagement.switchUser();
                        }
                        visible: sessionManagement.canSwitchUser
                    }
                ]

                authenticationTypeItem: RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    visible: authenticationTypeRepeater.count > 1

                    Repeater {
                        id: authenticationTypeRepeater
                        model: ScreenLocker.AuthenticatorModel

                        delegate: PlasmaComponents3.Button {
                            required property int type
                            required property string iconName
                            required property bool passwordField
                            required property bool expectingPrompt
                            required property string tooltip
                            required property bool showPrompt
                            required property bool functional

                            onFunctionalChanged: {
                                if (functional) {
                                    return
                                }
                                root.notification = ""
                                mainBlock.passwordInputVisible = false
                                lockScreenUi.handleMessage(KI18n.i18ndc(
                                    "plasma_shell_org.kde.plasma.desktop",
                                    "@info:status",
                                    "This authentication method is not functioning correctly. Please try another method, and check your system configuration."))
                            }

                            // Be careful if you remove this to ensure defunct handling is present in all scenarios (e.g. onClicked)
                            enabled: functional
                            icon.name: iconName
                            icon.color: functional ? undefined : Kirigami.Theme.negativeTextColor
                            checked: authenticator.authenticator === type
                            onClicked: {
                                authenticator.authenticator = type
                                root.notification = ""
                                mainBlock.passwordInputVisible = passwordField
                                lockScreenUi.expectingPrompt = expectingPrompt
                                lockScreenUi.showPrompt = showPrompt
                            }

                            PlasmaComponents3.ToolTip.text: tooltip
                            PlasmaComponents3.ToolTip.delay: Kirigami.Units.toolTipDelay
                            PlasmaComponents3.ToolTip.visible: hovered

                            Component.onCompleted: {
                                if (checked) {
                                    clicked()
                                }
                            }
                        }
                    }
                }

                notificationMessage: {
                    const parts = [];
                    if (capsLockState.locked) {
                        parts.push(i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:status", "Caps Lock is on"));
                    }
                    if (accessibilityStatus.slowKeysEnabled) {
                        parts.push(i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:status", "Slow Keys are enabled"));
                    }
                    if (root.notification) {
                        parts.push(root.notification);
                    }
                    if (parts.length === 0 && lockScreenUi.testState === "error") {
                        parts.push(i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:status", "Unlocking failed"));
                    }
                    if (parts.length === 0 && (authenticator.pamTimeout || lockScreenUi.testState === "authenticating")) {
                        parts.push(i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:status", "Checking password…"));
                    }
                    if (parts.length === 0) {
                        if (authenticator.authenticatorTypes & ScreenLocker.Authenticator.Fingerprint) {
                            parts.push(i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:usagetip", "(or scan your fingerprint on the reader)"));
                        } else if (authenticator.authenticatorTypes & ScreenLocker.Authenticator.Smartcard) {
                            parts.push(i18ndc("plasma_shell_org.kde.plasma.desktop", "@info:usagetip", "(or scan your smartcard)"));
                        }
                    }
                    return parts.join(" • ");
                }

                onPasswordResult: password => {
                    if (authenticator.pamTimeout) {
                        lockScreenUi.pendingPassword = password
                        mainBlock.enabled = false
                    } else {
                        authenticator.respond(password)
                    }
                }

            }
        }

        Loader {
            z: 2
            active: root.viewVisible
            source: "LockOsd.qml"
            anchors {
                horizontalCenter: parent.horizontalCenter
                bottom: clusterHost.top
                bottomMargin: Kirigami.Units.smallSpacing * 3
            }
        }

        // Note: Containment masks stretch clickable area of their buttons to
        // the screen edges, essentially making them adhere to Fitts's law.
        // Stock WallpaperFader expects a footer target. The virtual
        // keyboard button now lives with the other action chips.
        Item { id: footer }
    }
}
