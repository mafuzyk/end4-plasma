#!/usr/bin/env python3
"""Offscreen integration probe for the real first-run QML and Process lifetime."""

import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]
QS = shutil.which(os.environ.get("QS_BIN", "qs"))


def wait_for(check, timeout=6):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        if check():
            return True
        time.sleep(0.05)
    return False


def live(pid, marker):
    """Ignore zombies and never consider unrelated/recycled PIDs ours."""
    proc = Path(f"/proc/{pid}")
    try:
        return (os.fsencode(marker) in (proc / "cmdline").read_bytes()
                and (proc / "stat").read_text().rsplit(")", 1)[1].split()[0] != "Z")
    except FileNotFoundError:
        return False


def probe(parent_dir, compositor):
    base = parent_dir / compositor
    shell, bin_dir = base / "qml", base / "bin"
    paths = {name: base / name.lower() for name in (
        "HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME",
        "XDG_CACHE_HOME", "XDG_RUNTIME_DIR")}
    for path in (*paths.values(), bin_dir, shell / "services",
                 shell / "modules/common/functions"):
        path.mkdir(parents=True, mode=0o700)
    ready = base / "welcome.pid"
    marker = str(shell / "welcome.qml")
    (paths["XDG_STATE_HOME"] / "user").mkdir()
    (paths["XDG_STATE_HOME"] / "user/first_run.txt").touch()
    shutil.copyfile(ROOT / "shell/services/FirstRunExperience.qml",
                    shell / "services/FirstRunExperience.qml")
    def qml(path, content):
        (shell / path).write_text(content)

    qml("services/WM.qml", f'pragma Singleton\nimport QtQuick\nQtObject {{ property string compositor: "{compositor}" }}\n')
    qml("modules/common/Directories.qml", """pragma Singleton
import QtQuick
import Quickshell
QtObject {
    property string state: Quickshell.env("XDG_STATE_HOME")
    property string assetsPath: state
    property string wallpaperSwitchScriptPath: "/usr/bin/true"
}
""")
    qml("modules/common/functions/FileUtils.qml", """pragma Singleton
import QtQuick
QtObject { function trimFileProtocol(value) { return String(value).replace("file://", ""); } }
""")
    qml("shell.qml", """import QtQuick
import Quickshell
import Quickshell.Io
import qs.services
ShellRoot {
    id: root
    Component.onCompleted: FirstRunExperience.handleFirstRun()
    Timer { id: stopTimer; interval: 30; onTriggered: Qt.quit() }
    IpcHandler {
        target: "welcomeTest"
        function stop(): void { stopTimer.start(); }
    }
}
""")
    stub = bin_dir / "qs"
    stub.write_text(f"""#!{sys.executable}
import os, pathlib, sys, time
assert sys.argv[1:] == ["-p", {marker!r}], sys.argv
path = pathlib.Path({str(ready)!r})
temp = path.with_suffix(".tmp")
temp.write_text(str(os.getpid()))
temp.rename(path)
time.sleep(30)
""")
    stub.chmod(0o700)
    env = os.environ.copy()
    for name in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "XAUTHORITY",
                 "QT_QPA_PLATFORMTHEME", "QT_PLUGIN_PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH"):
        env.pop(name, None)
    env.update({name: str(path) for name, path in paths.items()})
    env.update(PATH=f"{bin_dir}:" + env["PATH"], QT_QPA_PLATFORM="offscreen",
               QT_NO_XDG_DESKTOP_PORTAL="1", XDG_SESSION_TYPE="tty")
    unrelated = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
    welcome = None
    with (base / "quickshell.log").open("w") as log:
        parent = subprocess.Popen([QS, "-n", "-p", str(shell / "shell.qml")],
                                  env=env, stdout=log, stderr=subprocess.STDOUT)
        try:
            if not wait_for(ready.is_file):
                raise AssertionError((base / "quickshell.log").read_text())
            welcome = int(ready.read_text())
            assert live(welcome, marker), f"{compositor}: welcome did not stay alive before shutdown"
            stop = subprocess.run([QS, "ipc", "--pid", str(parent.pid), "call", "welcomeTest", "stop"],
                                  env=env, capture_output=True, text=True, timeout=6)
            assert stop.returncode == 0, stop.stderr or stop.stdout
            assert parent.wait(timeout=6) == 0
            if compositor == "kwin":
                assert wait_for(lambda: not live(welcome, marker), 3), \
                    "kwin: welcome survived after the owning shell stopped"
            else:
                assert live(welcome, marker), "Hyprland welcome should retain its old detached behavior"
            assert unrelated.poll() is None, "Unrelated process was stopped"
        finally:
            if parent.poll() is None:
                parent.kill()
                parent.wait()
            if welcome is not None and live(welcome, marker):
                os.kill(welcome, signal.SIGTERM)
            if unrelated.poll() is None:
                unrelated.terminate()
                unrelated.wait()
    print(f"PASS {compositor}")


if __name__ == "__main__":
    if not QS:
        sys.exit("Quickshell is required (set QS_BIN if not on PATH)")
    if "DBUS_SESSION_BUS_ADDRESS" in os.environ and os.environ.get("END4_WELCOME_TEST_PRIVATE_BUS") != "1":
        sys.exit("Run with: dbus-run-session -- env END4_WELCOME_TEST_PRIVATE_BUS=1 python3 kde/tests/welcome_lifecycle.py")
    scratch = Path(os.environ.get("TMPDIR", "/tmp/opencode"))
    with tempfile.TemporaryDirectory(prefix="end4-welcome-", dir=scratch) as directory:
        for compositor in ("kwin", "hyprland"):
            probe(Path(directory), compositor)
