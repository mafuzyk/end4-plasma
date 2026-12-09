pragma Singleton
import Quickshell
import qs.services
import qs.modules.common

Singleton {
    id: root

    function closeAllWindows() {
        HyprlandData.windowList.map(w => w.pid).forEach(pid => {
            Quickshell.execDetached(["kill", pid]);
        });
    }

    function changePassword() {
        Quickshell.execDetached(["bash", "-c", `${Config.options.apps.changePassword}`]);
    }

    function lock() {
        if (WM.compositor === "niri") {
            Quickshell.execDetached(["qs", "-c", "end4-pC", "ipc", "call", "lock", "activate"]);
        } else {
            Quickshell.execDetached(["loginctl", "lock-session"]);
        }
    }

    function suspend() {
        if (WM.compositor === "kwin")
            Quickshell.execDetached(["systemctl", "suspend"]);
        else
            Quickshell.execDetached(["bash", "-c", "systemctl suspend || loginctl suspend"]);
    }

    function logout() {
        closeAllWindows();
        if (WM.compositor === "niri") {
            Quickshell.execDetached(["niri", "msg", "action", "quit"]);
        } else if (WM.compositor === "kwin") {
            // Plasma handles session teardown (saves state, stops ksmserver).
            Quickshell.execDetached(["bash", "-c", `qdbus6 org.kde.Shutdown /Shutdown logout || loginctl terminate-session "$XDG_SESSION_ID"`]);
        } else {
            Quickshell.execDetached(["pkill", "-i", "Hyprland"]);
        }
    }

    function launchTaskManager() {
        Quickshell.execDetached(["bash", "-c", `${Config.options.apps.taskManager}`]);
    }

    function hibernate() {
        if (WM.compositor === "kwin")
            Quickshell.execDetached(["systemctl", "hibernate"]);
        else
            Quickshell.execDetached(["bash", "-c", `systemctl hibernate || loginctl hibernate`]);
    }

    function poweroff() {
        closeAllWindows();
        if (WM.compositor === "kwin")
            Quickshell.execDetached(["bash", "-c", `qdbus6 org.kde.Shutdown /Shutdown logoutAndShutdown || systemctl poweroff`]);
        else
            Quickshell.execDetached(["bash", "-c", `systemctl poweroff || loginctl poweroff`]);
    }

    function reboot() {
        closeAllWindows();
        if (WM.compositor === "kwin")
            Quickshell.execDetached(["bash", "-c", `qdbus6 org.kde.Shutdown /Shutdown logoutAndReboot || systemctl reboot`]);
        else
            Quickshell.execDetached(["bash", "-c", `reboot || loginctl reboot`]);
    }

    function rebootToFirmware() {
        closeAllWindows();
        if (WM.compositor === "kwin")
            Quickshell.execDetached(["systemctl", "reboot", "--firmware-setup"]);
        else
            Quickshell.execDetached(["bash", "-c", `systemctl reboot --firmware-setup || loginctl reboot --firmware-setup`]);
    }
}
