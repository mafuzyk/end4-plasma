import QtQuick

// Disposable fake for the SDDM `sddm` context object. mode:
//   "fail" -> loginFailed after 700 ms (wrong-password state)
//   "ok"   -> loginSucceeded after 700 ms
//   "hang" -> never answers (authenticating state)
// Never performs real authentication.
QtObject {
    id: root

    signal loginFailed
    signal loginSucceeded

    property string mode: "fail"
    property string hostName: "mock-host"
    property bool canHibernate: true
    property bool canSuspend: true
    property bool canReboot: true
    property bool canPowerOff: true

    property string lastUsername: ""
    property string lastPasswordLength: ""
    property int lastSessionIndex: -1
    property string lastPowerAction: ""

    function login(username, password, sessionIndex) {
        lastUsername = username;
        lastPasswordLength = String(password.length);
        lastSessionIndex = sessionIndex;
        if (mode === "fail")
            failTimer.start();
        else if (mode === "ok")
            okTimer.start();
        // "hang": no response on purpose.
    }
    function suspend() { lastPowerAction = "suspend"; }
    function reboot() { lastPowerAction = "reboot"; }
    function powerOff() { lastPowerAction = "powerOff"; }
    function hibernate() { lastPowerAction = "hibernate"; }

    property Timer failTimer: Timer {
        interval: 700
        onTriggered: root.loginFailed()
    }
    property Timer okTimer: Timer {
        interval: 700
        onTriggered: root.loginSucceeded()
    }
}
