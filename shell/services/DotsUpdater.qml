pragma Singleton

import qs
import QtQuick
import Quickshell

Singleton {
    id: root

    readonly property bool kdeSessionHint: /kde|plasma|kwin/i.test(
        [Quickshell.env("XDG_CURRENT_DESKTOP"), Quickshell.env("XDG_SESSION_DESKTOP")].join(" "))
    readonly property bool legacyUpdateSupported: ["hyprland", "niri", "sway", "mango"].includes(WM.compositor)
        && !root.kdeSessionHint
    readonly property bool updateDotsSupported: WM.compositor === "kwin" || root.legacyUpdateSupported
    readonly property string unavailableReason: Translation.tr("Shell updates are not available in this session.")

    function runSystemUpdate() {
        Quickshell.execDetached([
            "kitty", "--hold",
            "fish", "-i", "-l", "-c",
            "if type -q yay; yay -Syu --combinedupgrade=false; else if type -q paru; paru -Syu; else; sudo pacman -Syu; end"
        ])
        Qt.callLater(() => GlobalStates.settingsOpen = false)
    }

    function runUpdateDots() {
        if (WM.compositor === "kwin") {
            Quickshell.execDetached(["kitty", "--hold", "python3",
                Quickshell.shellPath("scripts/end4-plasma-update.py")]);
            return;
        }
        if (!root.legacyUpdateSupported)
            return;
        const updateScript = `
            set -e
            DIR="$HOME/.config/quickshell"

            rm -rf "$DIR/end4-pC-tmp"
            git clone https://github.com/pctrade/end4-pC.git "$DIR/end4-pC-tmp"

            rm -rf "$DIR/end4-pC-old"
            [ -d "$DIR/end4-pC" ] && mv "$DIR/end4-pC" "$DIR/end4-pC-old"
            mv "$DIR/end4-pC-tmp" "$DIR/end4-pC"

            killall qs 2>/dev/null || true
            sleep 0.5
            setsid qs -c end4-pC >/tmp/qs.log 2>&1 < /dev/null &
            disown

            rm -rf "$DIR/end4-pC-old"
        `

        Quickshell.execDetached(["kitty", "--hold", "bash", "-c", updateScript])
        Qt.callLater(() => GlobalStates.settingsOpen = false)
    }
}
