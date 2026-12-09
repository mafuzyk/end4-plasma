pragma Singleton
import Quickshell

/**
 * Launches applications outside the shell's systemd cgroup.
 *
 * Anything started with Quickshell.execDetached() is a child of the shell, so it
 * inherits app-end4\x2dpC@autostart.service and dies with it on a restart. Routing
 * launches through `systemd-run --user --scope` gives each app its own transient
 * scope instead. If systemd-run or the user manager is unavailable, the command
 * is exec'd normally.
 */
Singleton {
    id: root

    // Runs "$@" in its own scope when possible. A plain `||` fallback is not
    // safe: systemd-run --scope forwards the child's exit code, so a failed app
    // would be launched twice.
    readonly property string scopeGuard: 'unset ELECTRON_RUN_AS_NODE; if command -v systemd-run >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then exec systemd-run --user --scope --quiet --collect -- "$@"; fi; exec "$@"'

    function execDetached(command, workingDirectory) {
        if (!command || command.length === 0)
            return;
        Quickshell.execDetached({
            command: ["bash", "-c", root.scopeGuard, "end4-launch", ...command],
            workingDirectory: workingDirectory ?? ""
        });
    }

    // DesktopEntry and DesktopAction both expose command and execute().
    // Actions have no working directory of their own; pass their entry's one.
    function launch(entry, workingDirectory) {
        if (!entry)
            return;
        root.execDetached(entry.command, workingDirectory ?? entry.workingDirectory);
    }
}
