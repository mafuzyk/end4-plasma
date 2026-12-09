import QtQuick
import QtQuick.Controls
import "../../login/sddm-theme/end4-plasma" as End4Theme

// Mock harness for the end4-plasma SDDM theme. Loads the real theme
// components with fixture objects instead of greeter context
// properties, then captures a PNG with grabToImage and quits.
//
// Usage (Qt6 qml runtime, note the "--"):
//   harness.qml scheme=dark|light scale=1.0|1.25|2.0 state=idle|typing|
//     authenticating|error|caps users=1|2|0 out=/abs/path.png w=1920 h=1080
// The fixture password ("fixture-pass") is disposable and fake.
ApplicationWindow {
    id: window
    visible: true
    width: 1920
    height: 1080
    color: "black"
    title: "end4-plasma SDDM mock harness"

    property var args: ({})
    property bool shotDone: false

    function arg(name, fallback) {
        return args[name] !== undefined ? args[name] : fallback;
    }

    Component.onCompleted: {
        const parsed = {};
        const argv = Qt.application.arguments;
        for (let i = 0; i < argv.length; i++) {
            const eq = argv[i].indexOf("=");
            if (eq > 0)
                parsed[argv[i].substring(0, eq)] = argv[i].substring(eq + 1);
        }
        args = parsed;
        window.width = parseInt(arg("w", "1920"), 10);
        window.height = parseInt(arg("h", "1080"), 10);

        const scheme = arg("scheme", "dark");
        mockConfig.colorScheme = scheme;
        mockConfig.wallpaper = scheme === "light" ? "wallpaper-light-blurred.jpg" : "wallpaper-blurred.jpg";
        mockConfig.scale = parseFloat(arg("scale", "1.0"));
        mockSddm.hostName = arg("host", "mock-host");
        mockKeyboard.capsLock = arg("state", "idle") === "caps";

        const users = arg("users", "1");
        if (users === "2") {
            mockUserModel.append({ "name": "nova", "realName": "Nova", "icon": "" });
        } else if (users === "0") {
            mockUserModel.clear();
        }

        const state = arg("state", "idle");
        if (state === "typing" || state === "authenticating" || state === "error" || state === "caps")
            loginScreen.setPasswordText("fixture-pass");
        if (state === "authenticating") {
            mockSddm.mode = "hang";
            startTimer.start();
        } else if (state === "error") {
            mockSddm.mode = "fail";
            startTimer.start();
        }
    }

    Timer {
        id: startTimer
        interval: 900
        onTriggered: loginScreen.startLoginInternal(loginScreen.currentCardUsername(), "fixture-pass")
    }

    Timer {
        interval: 2600
        running: true
        onTriggered: {
            if (window.shotDone || window.arg("externalCapture", "0") === "1")
                return;
            window.shotDone = true;
            const out = window.arg("out", "/tmp/opencode/sddm-mock.png");
            const started = loginScreen.grabToImage(function (result) {
                if (result.saveToFile(out)) {
                    console.log("grabbed -> " + out);
                    Qt.quit();
                } else {
                    console.error("failed to save " + out);
                    Qt.exit(1);
                }
            });
            if (!started)
                Qt.exit(1);
        }
    }

    MockSddm { id: mockSddm }
    MockUserModel { id: mockUserModel }
    MockSessionModel { id: mockSessionModel }
    MockKeyboard { id: mockKeyboard }
    MockConfig { id: mockConfig }

    End4Theme.LoginScreen {
        id: loginScreen
        anchors.fill: parent
        sddmRef: mockSddm
        userModelRef: mockUserModel
        sessionModelRef: mockSessionModel
        keyboardRef: mockKeyboard
        configRef: mockConfig
    }
}
