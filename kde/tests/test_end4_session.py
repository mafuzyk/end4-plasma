"""Regression tests for the Plasma splash handshake in ``end4-session``.

``plasma-splash-ready`` is the only stage end4-pC has to replace: plasmashell
normally sends the final ksplash stage, but the dedicated session suppresses
plasmashell, so ksplashqml used to stay visible until its 30 s safety timeout
(login 16:07:23 -> 16:07:54 in the journal). These tests pin the guard rails
without a bus or a compositor: the helper must never signal when end4 does not
own the desktop, must never auto-activate a dismissed splash, and must use the
bus named by DBUS_SESSION_BUS_ADDRESS.

The real-bus version of this check lives in ``splash_ready_kwin.sh``.
"""

from __future__ import annotations

import os
import re
import stat
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SESSION_SCRIPT = ROOT / "kde" / "bin" / "end4-session"


def write_executable(path: Path, body: str) -> None:
    path.write_text(textwrap.dedent(body), encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)


class PlasmaSplashReadyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="end4-splash-ready-")
        self.root = Path(self.temp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "calls.log"
        self.log.touch()

        # busctl stub: answers NameHasOwner from env and records setStage.
        write_executable(
            self.bin / "busctl",
            """\
            #!/usr/bin/env bash
            printf 'busctl %s\\n' "$*" >> "$CALL_LOG"
            case "$*" in
                *NameHasOwner*org.kde.plasmashell*) printf 'b %s\\n' "${PLASMA_OWNER:-false}" ;;
                *NameHasOwner*org.kde.KSplash*) printf 'b %s\\n' "${KS_OWNER:-true}" ;;
                *setStage*) printf 'b true\\n' ;;
                *) printf 'b true\\n' ;;
            esac
            """,
        )
        # qs stub: reports readiness and records every invocation.
        write_executable(
            self.bin / "qs",
            """\
            #!/usr/bin/env bash
            printf 'qs %s\\n' "$*" >> "$CALL_LOG"
            if [[ "$*" == *"call startup isReady"* ]]; then
                printf '%s\\n' "${QS_READY:-false}"
            fi
            """,
        )
        # Any systemctl/sleep call would be a bug in this path: record it.
        write_executable(
            self.bin / "systemctl",
            """\
            #!/usr/bin/env bash
            printf 'systemctl %s\\n' "$*" >> "$CALL_LOG"
            exit 0
            """,
        )

    def tearDown(self) -> None:
        self.temp.cleanup()

    def env(self, **overrides: str) -> dict[str, str]:
        env = {
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "HOME": str(self.root),
            "CALL_LOG": str(self.log),
            "DBUS_SESSION_BUS_ADDRESS": "unix:path=/tmp/end4-test-bus",
            "END4_SESSION": "1",
            "END4_SPLASH_READY_TIMEOUT": "1",
            "QS_READY": "true",
            "KS_OWNER": "true",
            "PLASMA_OWNER": "false",
        }
        for key, value in overrides.items():
            if value is None:
                env.pop(key, None)
            else:
                env[key] = value
        return env

    def run_helper(self, **overrides: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [str(SESSION_SCRIPT), "--plasma-splash-ready"],
            env=self.env(**overrides),
            text=True,
            capture_output=True,
            timeout=20,
            check=False,
        )

    def calls(self) -> list[str]:
        return self.log.read_text(encoding="utf-8").splitlines()

    def stage_calls(self) -> list[str]:
        return [line for line in self.calls() if "setStage" in line]

    def test_skips_entirely_outside_the_end4_session(self) -> None:
        result = self.run_helper(END4_SESSION=None)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.stage_calls(), [])

    def test_skips_without_a_session_bus(self) -> None:
        result = self.run_helper(DBUS_SESSION_BUS_ADDRESS=None)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.stage_calls(), [])

    def test_never_signals_while_plasmashell_owns_the_desktop(self) -> None:
        result = self.run_helper(PLASMA_OWNER="true", QS_READY="true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.stage_calls(), [])

    def test_never_signals_before_the_shell_reports_ready(self) -> None:
        result = self.run_helper(QS_READY="false")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.stage_calls(), [])
        # Readiness is the gate: the splash owner is only consulted afterwards.
        self.assertFalse(
            any("NameHasOwner org.kde.KSplash" in line for line in self.calls()),
            self.calls(),
        )

    def test_never_auto_activates_an_absent_splash(self) -> None:
        result = self.run_helper(KS_OWNER="false")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.stage_calls(), [])
        self.assertTrue(
            any("NameHasOwner s org.kde.KSplash" in line for line in self.calls()),
            self.calls(),
        )

    def test_signals_ksmserver_then_desktop_on_the_private_bus(self) -> None:
        result = self.run_helper()
        self.assertEqual(result.returncode, 0, result.stderr)
        stages = self.stage_calls()
        self.assertEqual(len(stages), 2, stages)
        self.assertIn("setStage s ksmserver", stages[0])
        self.assertIn("setStage s desktop", stages[1])
        for call in stages:
            self.assertIn("--address=unix:path=/tmp/end4-test-bus", call)
            self.assertIn("--auto-start=no", call)
        # The name probes must also be activation-free.
        for call in self.calls():
            if "NameHasOwner" in call:
                self.assertIn("--auto-start=no", call)

    def test_uses_qs_ipc_for_readiness(self) -> None:
        self.run_helper()
        self.assertTrue(
            any("-c end4-pC" in line and "call startup isReady" in line for line in self.calls()),
            self.calls(),
        )

    def test_does_not_touch_systemd_in_the_handshake_path(self) -> None:
        self.run_helper()
        self.assertFalse(
            any(line.startswith("systemctl") for line in self.calls()),
            self.calls(),
        )

    def test_timeout_is_bounded(self) -> None:
        result = self.run_helper(QS_READY="false", END4_SPLASH_READY_TIMEOUT="1")
        self.assertEqual(result.returncode, 0, result.stderr)


class SessionDisplayEnvImportTests(unittest.TestCase):
    """``import_session_display_env`` must supply XAUTHORITY to the shell.

    X11-only apps launched by the shell (Electron builds defaulting to the X11
    Ozone platform) die with "Missing X server or $DISPLAY" when XAUTHORITY is
    absent, because they cannot authenticate to XWayland. The autostart
    service environment can predate Plasma importing it into the user manager,
    so the session script re-imports it from ``show-environment``.
    """

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="end4-session-env-")
        self.root = Path(self.temp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.fake_env = self.root / "show-environment.txt"
        self.fake_env.write_text(
            "WAYLAND_DISPLAY=wayland-test\n"
            "DISPLAY=:99\n"
            "XAUTHORITY=/run/user/1000/xauth_test\n"
            "QT_WAYLAND_RECONNECT=1\n",
            encoding="utf-8",
        )
        write_executable(
            self.bin / "systemctl",
            """\
            #!/usr/bin/env bash
            case "$*" in
                *show-environment*) cat "$FAKE_SHOW_ENV" ;;
                *) exit 0 ;;
            esac
            """,
        )

    def tearDown(self) -> None:
        self.temp.cleanup()

    def run_import(self, **overrides: str) -> dict[str, str]:
        script = SESSION_SCRIPT.read_text(encoding="utf-8")
        match = re.search(
            r"^import_session_display_env\(\) \{.*?^\}\n",
            script,
            flags=re.MULTILINE | re.DOTALL,
        )
        self.assertIsNotNone(match, "import_session_display_env not found")
        runner = self.root / "run-import.sh"
        runner.write_text(
            match.group(0)
            + "import_session_display_env\n"
            + "printf 'XAUTHORITY=%s\\n' \"${XAUTHORITY:-}\"\n"
            + "printf 'WAYLAND_DISPLAY=%s\\n' \"${WAYLAND_DISPLAY:-}\"\n",
            encoding="utf-8",
        )
        env = {
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "HOME": str(self.root),
            "FAKE_SHOW_ENV": str(self.fake_env),
        }
        for key, value in overrides.items():
            if value is None:
                env.pop(key, None)
            else:
                env[key] = value
        result = subprocess.run(
            ["bash", str(runner)],
            env=env,
            text=True,
            capture_output=True,
            timeout=20,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return dict(
            line.split("=", 1)
            for line in result.stdout.splitlines()
            if "=" in line
        )

    def test_imports_xauthority_when_unset(self) -> None:
        values = self.run_import()
        self.assertEqual(values["XAUTHORITY"], "/run/user/1000/xauth_test")
        self.assertEqual(values["WAYLAND_DISPLAY"], "wayland-test")

    def test_keeps_existing_xauthority(self) -> None:
        values = self.run_import(XAUTHORITY="/run/user/1000/xauth_existing")
        self.assertEqual(values["XAUTHORITY"], "/run/user/1000/xauth_existing")


if __name__ == "__main__":
    unittest.main()
