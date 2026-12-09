pragma Singleton

import QtQml

import qs.modules.common
import qs.modules.common.functions
import Quickshell
import Quickshell.Io

Singleton {
    id: root
    property string firstRunFilePath: `${Directories.state}/user/first_run.txt`
    property string firstRunFileContent: "This file is just here to confirm you've been greeted :>"
    property string firstRunNotifSummary: "Welcome!"
    property string firstRunNotifBody: "Hit Super+/ for a list of keybinds"
    property string defaultWallpaperPath: FileUtils.trimFileProtocol(`${Directories.assetsPath}/images/default_wallpaper.png`)
    property string welcomeQmlPath: FileUtils.trimFileProtocol(Quickshell.shellPath("welcome.qml"))

    function load() {
        firstRunFileView.reload()
    }

    function enableNextTime() {
        Quickshell.execDetached(["rm", "-f", root.firstRunFilePath])
    }
    function disableNextTime() {
        Quickshell.execDetached(["bash", "-c", `echo '${root.firstRunFileContent}' > '${root.firstRunFilePath}'`])
    }

    property bool pendingFirstRun: false

    function maybeHandleFirstRun() {
        if (!root.pendingFirstRun || !Config.ready) return;
        root.pendingFirstRun = false;
        firstRunFileView.setText(root.firstRunFileContent);
        root.handleFirstRun();
    }

    Connections {
        target: Config
        function onReadyChanged() { root.maybeHandleFirstRun(); }
    }

    function handleFirstRun() {
        // Recreating the welcome marker after an upgrade must not replace
        // the wallpaper selected by a user with an existing config.
        if (!Config.options.background.wallpaperPath)
            Quickshell.execDetached([Directories.wallpaperSwitchScriptPath, root.defaultWallpaperPath])

        if (WM.compositor === "kwin")
            welcomeProcess.running = true
        else
            Quickshell.execDetached(["bash", "-c", `qs -p '${root.welcomeQmlPath}'`])
    }

    // Scope the automatic welcome to this shell without touching unrelated QS instances.
    Process {
        id: welcomeProcess
        command: ["qs", "-p", root.welcomeQmlPath]
    }

    FileView {
        id: firstRunFileView
        path: Qt.resolvedUrl(firstRunFilePath)
        onLoadFailed: (error) => {
            if (error == FileViewError.FileNotFound) {
                root.pendingFirstRun = true;
                root.maybeHandleFirstRun();
            }
        }
    }
}
