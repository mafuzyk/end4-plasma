//@ pragma UseQApplication
//@ pragma Env QS_NO_RELOAD_POPUP=1
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000
//@ pragma Env QT_LOGGING_RULES=qt.text.font.db.info=false
// Remove two slashes below and adjust the value to change the UI scale
////@ pragma Env QT_SCALE_FACTOR=1
import "modules/common"
import "services"
import "panelFamilies"
import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

ShellRoot {
    id: root

    ReloadPopup {}

    // KWin port: instantiate the shortcut bridge so its Connections are live.
    property var kwinShortcuts: KWinShortcuts

    // Greeter snapshot writer: instantiate so its triggers/IPC are live.
    property var greeterSnapshot: GreeterSnapshot

    Process {
        id: autostartProc
        command: ["python3", `${Directories.scriptPath}/hyprland/autostart.py`]
    }

    Connections {
        target: Config
        function onReadyChanged() {
            if (!Config.ready) return

            if (WM.compositor === "niri") {
                Config.options.background.lockWall = ""
                Config.options.overview.enable = false
            }

            if (Config.options.hyprland.autostartApps.enable &&
                Config.options.hyprland.autostartApps.apps.length > 0 &&
                WM.compositor === "hyprland") {
                autostartProc.running = true
            }
        }
    }

    Timer {
        id: deferredServicesTimer
        interval: 250
        running: false
        repeat: false
        onTriggered: {
            Cliphist.refresh()
            Updates.load()
        }
    }

    Component.onCompleted: {
        MaterialThemeLoader.reapplyTheme()
        FirstRunExperience.load()
        ConflictKiller.load()
        Wallpapers.load()
        deferredServicesTimer.start()
    }
    
    PanelFamilyLoader {
        id: panelFamilyLoader
        identifier: "ii"
        component: IllogicalImpulseFamily {}
    }

    // The panel family is loaded synchronously by the LazyLoader, and the bar
    // windows are created once GlobalStates.startupLockPending clears. One
    // frame after that, the replacement desktop is on screen and the Plasma
    // splash may be dismissed (end4-session polls this through IPC).
    Timer {
        id: desktopReadyTimer
        interval: 250
        repeat: false
        running: Config.ready && panelFamilyLoader.active
                 && (!GlobalStates.startupLockPending || GlobalStates.screenLocked)
        onTriggered: GlobalStates.desktopReady = true
    }

    component PanelFamilyLoader: LazyLoader {
        required property string identifier
        active: Config.ready && Config.options.panelFamily === identifier
    }
}