import QtQuick
import QtQuick.Layouts
import QtQuick.Controls.Basic as QQC2

// Centered login card: avatar/user picker, username (only when the
// greeter model has no users), password field, Log in button and the
// status line (wrong password / Caps Lock). Height is content-driven
// so it never clips at 1.25x/2x scale.
Rectangle {
    id: root

    signal loginRequested(string username, string password)

    property var themeColors
    property real uiScale: 1.0
    property var userModelRef
    property bool authenticating: false
    property bool loginError: false
    property bool capsLockOn: false
    // Set by LoginScreen: next Tab stop after the Log in button.
    property Item nextTabItem: null

    readonly property bool hasUsers: userModelRef !== null && userModelRef !== undefined && (userModelRef.count || 0) > 0
    readonly property bool multipleUsers: (userModelRef ? (userModelRef.count || 0) : 0) > 1
    readonly property string currentUserName: hasUsers && userList.currentItem ? userList.currentItem.userName : ""
    readonly property string currentDisplayName: {
        if (!hasUsers || !userList.currentItem)
            return "";
        return userList.currentItem.displayName.length > 0 ? userList.currentItem.displayName : userList.currentItem.userName;
    }
    readonly property string statusText: {
        const parts = [];
        if (root.capsLockOn)
            parts.push(qsTr("Caps Lock is on"));
        if (root.loginError)
            parts.push(qsTr("Incorrect password"));
        return parts.join(" • ");
    }

    property alias passwordField: passwordField_
    property alias usernameField: usernameField_
    property alias loginButton: loginButton_
    property alias userList: userList_

    function selectedUsername() {
        return usernameField_.visible ? usernameField_.text : currentUserName;
    }
    function clearPassword() {
        passwordField_.text = "";
    }
    function focusPassword() {
        passwordField_.forceActiveFocus();
    }
    function focusFirstControl() {
        if (usernameField_.visible)
            usernameField_.forceActiveFocus();
        else
            passwordField_.forceActiveFocus();
    }

    implicitWidth: Math.round(400 * uiScale)
    implicitHeight: cardColumn.implicitHeight + Math.round(56 * uiScale)
    radius: Math.round(30 * uiScale)
    color: themeColors ? themeColors.card : "#888888"
    border.width: 1
    border.color: themeColors ? themeColors.borderOnGlass : "gray"

    ColumnLayout {
        id: cardColumn
        anchors.fill: parent
        anchors.margins: Math.round(28 * uiScale)
        spacing: Math.round(14 * uiScale)

        // Avatar / user picker. Shown whenever the model has users;
        // with one user it is just the centered avatar (no picker
        // affordance, no Tab stop). With several users each avatar is
        // a Tab stop landing on the password field.
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.round(88 * root.uiScale)
            visible: root.hasUsers

            ListView {
                id: userList_
                anchors.centerIn: parent
                width: Math.min(parent.width, root.multipleUsers
                                ? (root.userModelRef.count * (Math.round(72 * root.uiScale) + Math.round(16 * root.uiScale)))
                                : Math.round(72 * root.uiScale))
                height: Math.round(84 * root.uiScale)
                orientation: ListView.Horizontal
                spacing: Math.round(16 * root.uiScale)
                boundsBehavior: Flickable.StopAtBounds
                clip: false
                model: root.userModelRef
                currentIndex: {
                    if (!root.userModelRef)
                        return 0;
                    const last = root.userModelRef.lastIndex;
                    return (last === undefined || last === null || last < 0) ? 0 : last;
                }
                focus: false

                readonly property int avatarSize: Math.round(72 * root.uiScale)

                delegate: UserAvatar {
                    themeColors: root.themeColors
                    uiScale: root.uiScale
                    displayName: (model.realName !== undefined && model.realName !== null && model.realName.length > 0) ? model.realName : model.name
                    userName: model.name
                    iconSource: (model.icon !== undefined && model.icon !== null) ? String(model.icon) : ""
                    selected: ListView.isCurrentItem
                    activeFocusOnTab: root.multipleUsers
                    KeyNavigation.tab: passwordField_
                    onClicked: {
                        userList_.currentIndex = index;
                        root.focusPassword();
                    }
                }
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasUsers
            text: root.currentDisplayName
            color: root.themeColors ? root.themeColors.onSurface : "black"
            font.family: root.themeColors ? root.themeColors.fontFamily : ""
            font.pixelSize: Math.round(22 * root.uiScale)
            font.weight: Font.Medium
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            Accessible.role: Accessible.StaticText
        }

        // No-user-list fallback: ask for a username explicitly.
        QQC2.TextField {
            id: usernameField_
            Layout.fillWidth: true
            visible: !root.hasUsers
            enabled: !root.authenticating
            color: root.themeColors ? root.themeColors.onSurface : "black"
            placeholderText: qsTr("Username")
            placeholderTextColor: root.themeColors ? root.themeColors.onSurfaceVariant : "gray"
            font.family: root.themeColors ? root.themeColors.fontFamily : ""
            font.pixelSize: Math.round(16 * root.uiScale)
            leftPadding: Math.round(20 * root.uiScale)
            rightPadding: Math.round(20 * root.uiScale)
            topPadding: Math.round(14 * root.uiScale)
            bottomPadding: Math.round(14 * root.uiScale)
            implicitHeight: Math.round(52 * root.uiScale)
            Accessible.name: qsTr("Username")
            KeyNavigation.tab: passwordField_
            onAccepted: root.focusPassword()

            background: Rectangle {
                radius: height / 2
                color: root.themeColors ? root.themeColors.field : "white"
                border.width: 1
                border.color: root.themeColors ? root.themeColors.outline : "gray"
            }
        }

        PasswordField {
            id: passwordField_
            Layout.fillWidth: true
            themeColors: root.themeColors
            uiScale: root.uiScale
            errorState: root.loginError
            enabled: !root.authenticating
            KeyNavigation.tab: loginButton_
            KeyNavigation.backtab: usernameField_
            onAccepted: loginButton_.clicked()
            onEscapePressed: root.clearPassword()
        }

        QQC2.Button {
            id: loginButton_
            Layout.fillWidth: true
            Layout.preferredHeight: Math.round(52 * root.uiScale)
            enabled: !root.authenticating
            hoverEnabled: true
            Accessible.name: root.authenticating ? qsTr("Checking password") : qsTr("Log in")
            Accessible.role: Accessible.Button
            KeyNavigation.tab: root.nextTabItem
            onClicked: root.loginRequested(root.selectedUsername(), passwordField_.text)

            background: Item {
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Math.round(4 * root.uiScale)
                    radius: height / 2
                    color: "transparent"
                    border.width: 2
                    border.color: root.themeColors ? root.themeColors.focusRing : "gray"
                    visible: loginButton_.activeFocus
                }
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Math.round(2 * root.uiScale)
                    radius: height / 2
                    color: root.themeColors ? root.themeColors.focusRingGap : "transparent"
                    visible: loginButton_.activeFocus
                }
                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: root.themeColors ? (loginButton_.enabled ? root.themeColors.primary : root.themeColors.primaryContainer) : "gray"
                }
            }

            contentItem: Item {
                Row {
                anchors.centerIn: parent
                spacing: Math.round(10 * root.uiScale)

                QQC2.BusyIndicator {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.round(20 * root.uiScale)
                    height: Math.round(20 * root.uiScale)
                    visible: root.authenticating
                    running: root.authenticating && visible
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.authenticating ? qsTr("Checking…") : qsTr("Log in")
                    color: root.themeColors ? (loginButton_.enabled ? root.themeColors.primaryInk : root.themeColors.primaryContainerInk) : "black"
                    font.family: root.themeColors ? root.themeColors.fontFamily : ""
                    font.pixelSize: Math.round(16 * root.uiScale)
                    font.weight: Font.Medium
                    horizontalAlignment: Text.AlignHCenter
                }
                }
            }
        }

        // Status line height is reserved so error/caps text never
        // shifts the card layout.
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.round(22 * root.uiScale)

            Text {
                anchors.centerIn: parent
                width: parent.width
                text: root.statusText
                visible: root.statusText.length > 0
                color: root.themeColors ? (root.loginError ? root.themeColors.error : root.themeColors.onSurfaceVariant) : "black"
                font.family: root.themeColors ? root.themeColors.fontFamily : ""
                font.pixelSize: Math.round(14 * root.uiScale)
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                wrapMode: Text.WordWrap
                Accessible.name: root.statusText
                Accessible.role: Accessible.StaticText
            }
        }
    }
}
