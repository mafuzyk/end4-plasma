import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.modules.common.functions
import qs.services

Process {
    id: screenshotProc
    running: true
    property string screenshotDir: Directories.screenshotTemp
    required property ShellScreen screen
    property string screenshotPath: `${screenshotDir}/image-${screen.name}`
    // KWin does not implement wlr-screencopy, so grim cannot capture here.
    // end4-screenshot-capture uses org.kde.KWin.ScreenShot2 instead.
    readonly property string kdeCaptureBinary: `${FileUtils.trimFileProtocol(Directories.home)}/.local/bin/end4-screenshot-capture`
    command: WM.compositor === "kwin"
        ? ["bash", "-c", `mkdir -p '${StringUtils.shellSingleQuoteEscape(screenshotDir)}' && '${StringUtils.shellSingleQuoteEscape(kdeCaptureBinary)}' '${StringUtils.shellSingleQuoteEscape(screen.name)}' '${StringUtils.shellSingleQuoteEscape(screenshotPath)}'`]
        : ["bash", "-c", `mkdir -p '${StringUtils.shellSingleQuoteEscape(screenshotDir)}' && grim -o '${StringUtils.shellSingleQuoteEscape(screen.name)}' '${StringUtils.shellSingleQuoteEscape(screenshotPath)}'`]

    onStarted: console.log("[TempScreenshot] started: " + JSON.stringify(command))
    onExited: (exitCode, exitStatus) => console.log("[TempScreenshot] exit " + exitCode + " status " + exitStatus)
}
