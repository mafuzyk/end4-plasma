"""Frozen protocol parity tests for the end4-pC KWin bridge.

Three layers:

1. The fixture itself is validated (schema, D-Bus names, CLI text).
2. The reference Python daemon is driven through every frozen behaviour.
3. The compiled Rust daemon (`kde/bridge-rs/target/release/end4-kwin-bridge`)
   is driven through the same behaviours over a real private D-Bus session and
   its unix socket.

Run: python3 -m unittest discover -s kde/tests -q
"""

from __future__ import annotations

import atexit
import contextlib
import importlib.util
import io
import json
import os
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
KDE_DIR = TESTS_DIR.parent
ROOT = KDE_DIR.parent
BRIDGE_PY = KDE_DIR / "bin/end4-kwin-bridge"
RUST_BIN = KDE_DIR / "bridge-rs/target/release/end4-kwin-bridge"
FIXTURE_PATH = TESTS_DIR / "fixtures/bridge-protocol.json"
FIXTURE = json.loads(FIXTURE_PATH.read_text())

SANDBOX_ROOT = Path("/tmp/opencode")
INSTALLED_SCRIPT_SUFFIX = "kwin/scripts/end4-pc-bridge/contents/code/main.js"


# ---------------------------------------------------------------------------
# Reference implementation import (isolated runtime dir, no host side effects)
# ---------------------------------------------------------------------------

_IMPORT_RUNTIME = tempfile.mkdtemp(prefix="end4-bridge-import-", dir=SANDBOX_ROOT)
atexit.register(shutil.rmtree, _IMPORT_RUNTIME, ignore_errors=True)


def load_reference():
    previous = os.environ.get("XDG_RUNTIME_DIR")
    os.environ["XDG_RUNTIME_DIR"] = _IMPORT_RUNTIME
    try:
        loader = SourceFileLoader("end4_bridge_reference", str(BRIDGE_PY))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        return module
    finally:
        if previous is None:
            os.environ.pop("XDG_RUNTIME_DIR", None)
        else:
            os.environ["XDG_RUNTIME_DIR"] = previous


REFERENCE = load_reference()


def expand(template: str, data_home: Path) -> str:
    return template.replace("$XDG_DATA_HOME", str(data_home))


def expand_value(value, data_home: Path):
    if isinstance(value, str):
        return expand(value, data_home)
    if isinstance(value, list):
        return [expand_value(item, data_home) for item in value]
    if isinstance(value, dict):
        return {key: expand_value(item, data_home) for key, item in value.items()}
    return value


def canonical(value) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


# ---------------------------------------------------------------------------
# 1. Fixture sanity
# ---------------------------------------------------------------------------


class FixtureShapeTest(unittest.TestCase):
    def test_schema(self):
        self.assertEqual(FIXTURE["schemaVersion"], 1)
        self.assertEqual(FIXTURE["protocol"], "end4-kwin-bridge")
        for key in ("environment", "dbus", "socket", "cli", "commands", "shortcuts"):
            self.assertIn(key, FIXTURE)

    def test_dbus_contract(self):
        dbus = FIXTURE["dbus"]
        self.assertEqual(dbus["service"], "org.end4.KWinBridge")
        self.assertEqual(dbus["objectPath"], "/State")
        self.assertEqual(dbus["interface"], "org.end4.KWinBridge")
        names = {method["name"] for method in dbus["methods"]}
        self.assertEqual(
            names, {"PushState", "Update", "WindowActivated", "ShortcutPressed", "Shortcut"}
        )
        for method in dbus["methods"]:
            self.assertEqual(method["in"], "s")
            self.assertEqual(method["out"], "")

    def test_kwin_script_calls_the_frozen_methods(self):
        source = (KDE_DIR / "kwin/end4-pc-bridge/contents/code/main.js").read_text()
        self.assertIn('callDBus(SERVICE, OBJECT, IFACE, "PushState", state)', source)
        self.assertIn('callDBus(SERVICE, OBJECT, IFACE, "WindowActivated"', source)
        self.assertIn('callDBus(SERVICE, OBJECT, IFACE, "ShortcutPressed", name)', source)

    def test_qml_socket_path_matches_fixture(self):
        source = (KDE_DIR / "overlay/services/KWinBridge.qml").read_text()
        self.assertIn('"/end4-kde/bridge.sock"', source)
        self.assertEqual(
            FIXTURE["environment"]["socketPath"],
            "$XDG_RUNTIME_DIR/end4-kde/bridge.sock",
        )

    def test_every_command_is_frozen(self):
        names = {entry["name"] for entry in FIXTURE["commands"]}
        for required in (
            "ping",
            "switchDesktop",
            "desktopDelta-default",
            "focusWindow",
            "closeWindow",
            "minimizeWindow",
            "maximizeWindow",
            "toggleFullscreen",
            "moveWindowToDesktop",
            "moveActiveWindowToDesktop",
            "moveWindowToPosition",
            "reloadScript",
            "unknown-command",
            "invalid-desktop-zero",
        ):
            self.assertIn(required, names)

    def test_dead_code_is_documented(self):
        self.assertIn(
            "_desktop_count_for", FIXTURE["shortcuts"]["deadCode"]
        )


# ---------------------------------------------------------------------------
# 2. Python implementation parity
# ---------------------------------------------------------------------------


class FakeRoot:
    def __init__(self, log, destination, path):
        self.log = log
        self.destination = destination
        self.path = path

    def __getattr__(self, member):
        def call(*args, **kwargs):
            self.log.append(
                {
                    "destination": self.destination,
                    "path": self.path,
                    "interface": kwargs.get("dbus_interface"),
                    "member": member,
                    "args": list(args),
                }
            )
            if member == "shortcutKeys":
                return []
            return None

        return call


class FakeBus:
    def __init__(self, log):
        self.log = log

    def get_object(self, destination, path, **_kwargs):
        return FakeRoot(self.log, destination, path)

    def call_blocking(self, destination, path, interface, member, signature, args):
        self.log.append(
            {
                "destination": destination,
                "path": path,
                "interface": interface,
                "member": member,
                "signature": signature,
                "args": list(args),
            }
        )


class FakeBridge:
    def __init__(self):
        self.log = []
        self.scripts = []
        self.bus = FakeBus(self.log)
        self.script_seq = 0
        self._move_shortcuts_ready = False

    def run_kwin_script(self, source):
        self.script_seq += 1
        self.scripts.append(source)


class PythonProtocolTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data_home = Path(tempfile.mkdtemp(prefix="end4-bridge-data-", dir=SANDBOX_ROOT))
        cls.script = cls.data_home / INSTALLED_SCRIPT_SUFFIX
        cls.script.parent.mkdir(parents=True)
        cls.script.write_text("// parity\n")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.data_home, ignore_errors=True)

    def setUp(self):
        self.previous_data = os.environ.get("XDG_DATA_HOME")
        os.environ["XDG_DATA_HOME"] = str(self.data_home)

    def tearDown(self):
        if self.previous_data is None:
            os.environ.pop("XDG_DATA_HOME", None)
        else:
            os.environ["XDG_DATA_HOME"] = self.previous_data

    # -- normalization ---------------------------------------------------

    def test_state_normalization(self):
        for case in FIXTURE["stateNormalization"]["cases"]:
            with self.subTest(case=case["name"]):
                if "nonObjectError" in case:
                    with self.assertRaises(Exception) as caught:
                        REFERENCE._without_shell_windows(case["input"])
                    self.assertEqual(type(caught.exception).__name__, case["nonObjectError"])
                else:
                    self.assertEqual(
                        REFERENCE._without_shell_windows(case["input"]),
                        case["expect"],
                    )

    def test_canonicalization(self):
        for case in FIXTURE["canonicalization"]["cases"]:
            with self.subTest(case=case["name"]):
                value = json.loads(case["input"])
                self.assertEqual(canonical(value), case["expect"])

    def test_dedupe_semantics(self):
        for case in FIXTURE["canonicalization"]["dedup"]:
            with self.subTest(case=case["name"]):
                first = REFERENCE._without_shell_windows(case["first"])
                second = REFERENCE._without_shell_windows(case["second"])
                self.assertEqual(canonical(json.loads(first)) != canonical(json.loads(second)), case["emitSecond"])

    # -- commands --------------------------------------------------------

    def test_commands(self):
        for case in FIXTURE["commands"]:
            with self.subTest(case=case["name"]):
                bridge = FakeBridge()
                REFERENCE.BRIDGE = bridge
                if case["name"] == "reloadScript-not-installed":
                    self.script.unlink()
                try:
                    try:
                        ack = REFERENCE.execute(dict(case["input"]))
                    except Exception as exc:  # noqa: BLE001 - parity target
                        if "expectedErrorTemplate" in case:
                            self.assertEqual(
                                str(exc), expand(case["expectedErrorTemplate"], self.data_home)
                            )
                        else:
                            self.assertEqual(str(exc), case["error"])
                    else:
                        self.assertNotIn("error", case)
                        expected_ack = case["ack"]
                        if isinstance(expected_ack, dict):
                            expected_ack = expand_value(expected_ack, self.data_home)
                        self.assertEqual(ack, expected_ack)
                finally:
                    REFERENCE.BRIDGE = None
                    if case["name"] == "reloadScript-not-installed":
                        self.script.write_text("// parity\n")

                self.assertEqual(bridge.scripts, case.get("scripts", []))
                expected_calls = [
                    expand_value(call, self.data_home)
                    for call in case.get("busCalls", [])
                ]
                self.assertEqual(bridge.log, expected_calls)
                if case.get("resetsMoveShortcutsReady"):
                    self.assertFalse(bridge._move_shortcuts_ready)

    # -- shortcuts -------------------------------------------------------

    def test_launcher_registration(self):
        class KG:
            def __init__(self):
                self.calls = []

            def doRegister(self, action_id, dbus_interface=None):
                self.calls.append(("doRegister", list(action_id)))

            def setShortcut(self, action_id, keys, flags, dbus_interface=None):
                self.calls.append(("setShortcut", list(action_id), list(keys), int(flags)))

        class Bus:
            def __init__(self, kg):
                self.kg = kg

            def get_object(self, destination, path, **_kwargs):
                self.assertEqual_destination = (destination, path)
                return self.kg

        kg = KG()
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            REFERENCE.setup_launcher_shortcut(Bus(kg))

        launcher = FIXTURE["shortcuts"]["launcher"]
        self.assertEqual(kg.calls[0], ("doRegister", launcher["actionId"]))
        self.assertEqual(kg.calls[1], ("setShortcut", launcher["actionId"], launcher["keys"], launcher["setShortcutFlag"]))
        self.assertIn(FIXTURE["dbus"]["prints"]["launcherRegistered"], output.getvalue())

    def test_move_desktop_shortcut_registration(self):
        class KG:
            def __init__(self):
                self.entries = {}
                self.calls = []

            def shortcutKeys(self, action_id, dbus_interface=None):
                self.calls.append({"member": "shortcutKeys", "args": [list(action_id)]})
                return self.entries.get(tuple(action_id), [])

            def setShortcutKeys(self, action_id, keys, flags, dbus_interface=None):
                self.calls.append(
                    {
                        "member": "setShortcutKeys",
                        "action": list(action_id),
                        "queries": [[list(sequence[0]) for sequence in keys]],
                        "flags": int(flags),
                    }
                )

        class Bus:
            def __init__(self, kg):
                self.kg = kg

            def get_object(self, destination, path, **_kwargs):
                return self.kg

        table = FIXTURE["shortcuts"]["moveWindowToDesktop"]
        kg = KG()
        for index, primary in enumerate(table["primaryKeys"], start=1):
            kg.entries[("kwin", f"end4-move-desktop-{index}", "", "")] = [[[primary, 0, 0, 0]]]
        kg.entries[("kwin", "end4-move-desktop-4", "", "")] = [[[0x01000021, 0, 0, 0]]]

        REFERENCE.BRIDGE = type("B", (), {"_move_shortcuts_ready": False, "bus": None})()
        try:
            REFERENCE.setup_move_desktop_shortcuts(Bus(kg))
            self.assertTrue(REFERENCE.BRIDGE._move_shortcuts_ready)
        finally:
            REFERENCE.BRIDGE = None

        self.assertEqual(kg.calls, table["calls"])
        set_calls = [call for call in kg.calls if call["member"] == "setShortcutKeys"]
        self.assertEqual(len(set_calls), 8, "customised desktop 4 is preserved")
        index6 = next(
            call
            for call in set_calls
            if call["action"][3] == "end4-pC: Move window to desktop 6"
        )
        self.assertEqual(len(index6["queries"][0]), 3)
        self.assertEqual(
            [sequence[0] for sequence in index6["queries"][0]],
            table["index6Keys"],
        )

    # -- CLI -------------------------------------------------------------

    def test_help_output(self):
        result = subprocess.run(
            [sys.executable, str(BRIDGE_PY), "--help"], capture_output=True, text=True
        )
        self.assertEqual(result.returncode, FIXTURE["cli"]["exitCodes"]["help"])
        self.assertEqual(result.stdout, FIXTURE["cli"]["helpText"])

    def test_argparse_errors(self):
        for name, expected in (
            ("--nope", FIXTURE["cli"]["badFlag"]),
            (("a", "b", "c"), FIXTURE["cli"]["extraPositional"]),
        ):
            with self.subTest(case=name):
                argv = [name] if isinstance(name, str) else list(name)
                result = subprocess.run(
                    [sys.executable, str(BRIDGE_PY), *argv], capture_output=True, text=True
                )
                self.assertEqual(result.returncode, expected["exitCode"])
                self.assertEqual(result.stderr, expected["stderr"])

    def test_missing_socket(self):
        runtime = tempfile.mkdtemp(prefix="end4-bridge-nosock-", dir=SANDBOX_ROOT)
        try:
            env = {**os.environ, "XDG_RUNTIME_DIR": runtime}
            result = subprocess.run(
                [sys.executable, str(BRIDGE_PY), "state"],
                capture_output=True,
                text=True,
                env=env,
            )
            expected = FIXTURE["cli"]["missingSocket"]["stderr"].replace(
                "{socketPath}", str(Path(runtime) / "end4-kde/bridge.sock")
            )
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stderr.strip(), expected)
        finally:
            shutil.rmtree(runtime, ignore_errors=True)


# ---------------------------------------------------------------------------
# 3. End-to-end driver, executed inside a private dbus-run-session
# ---------------------------------------------------------------------------

DRIVER_RESULT_ENV = "END4_BRIDGE_DRIVER_RESULT"


def _busctl(*args, timeout=10):
    return subprocess.run(
        ["busctl", "--user", *args], capture_output=True, text=True, timeout=timeout
    )


def _read_lines(sock: socket.socket, timeout: float, stop_after=None):
    """Collect NDJSON lines until `timeout`; stop early at `stop_after` lines."""
    lines = []
    deadline = time.monotonic() + timeout
    buffer = b""
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        ready, _, _ = select.select([sock], [], [], remaining)
        if not ready:
            break
        chunk = sock.recv(65536)
        if not chunk:
            break
        buffer += chunk
        while b"\n" in buffer:
            line, buffer = buffer.split(b"\n", 1)
            if line.strip():
                lines.append(line.decode("utf-8", "replace"))
        if stop_after is not None and len(lines) >= stop_after:
            break
    return lines


def _connect(path: str) -> socket.socket:
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(2.0)
    sock.connect(path)
    return sock


def assert_push_sequence(testcase, session):
    expected = {
        case["name"]: case
        for case in FIXTURE["stateNormalization"]["cases"]
        if "expectParsed" in case
    }
    testcase.assertEqual(len(session["pushes"]), len(expected))
    previous = None
    for entry in session["pushes"]:
        with testcase.subTest(case=entry["name"]):
            testcase.assertEqual(entry["rc"], 0, entry.get("stderr"))
            case = expected[entry["name"]]
            current = canonical(case["expectParsed"])
            emits = current != previous
            previous = current
            if emits:
                testcase.assertIsNotNone(entry["message"], "daemon emitted no state")
                testcase.assertEqual(entry["message"]["type"], "state")
                testcase.assertEqual(
                    canonical(entry["message"]["data"]), current
                )
            else:
                testcase.assertIsNone(
                    entry["message"], "duplicate snapshot was not suppressed"
                )
            testcase.assertEqual(entry["stateFile"], case["expect"])


def _rss_kb(pid: int) -> int:
    for line in Path(f"/proc/{pid}/status").read_text().splitlines():
        if line.startswith("VmRSS:"):
            return int(line.split()[1])
    return 0


def _private_sandbox_path(key: str) -> Path:
    raw = os.environ.get(key, "")
    if not raw:
        raise SystemExit(f"--inner-driver: {key} is not set")
    path = Path(raw)
    if not str(path.resolve()).startswith("/tmp/"):
        raise SystemExit(f"--inner-driver: {key} must live under /tmp/, got {path}")
    return path


def validate_sandbox_env() -> None:
    """Refuse to run outside a throwaway /tmp sandbox with a private bus.

    Runs before any file write or process start, so a misconfigured invocation
    can never touch the host HOME, XDG tree or session bus.
    """
    runtime = _private_sandbox_path("XDG_RUNTIME_DIR")
    for key in (
        "HOME",
        "XDG_CONFIG_HOME",
        "XDG_DATA_HOME",
        "XDG_STATE_HOME",
        "XDG_CACHE_HOME",
        "END4_BRIDGE_DRIVER_CONFIG",
        DRIVER_RESULT_ENV,
    ):
        _private_sandbox_path(key)
    mode = runtime.stat().st_mode & 0o777
    if mode != 0o700:
        raise SystemExit(f"--inner-driver: XDG_RUNTIME_DIR mode {mode:o} is not 0700")
    bus = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
    if not bus.startswith("unix:path=/tmp/"):
        raise SystemExit(f"--inner-driver: private session bus required, got {bus or 'none'}")
    host_bus = os.environ.get("END4_BRIDGE_HOST_BUS", "")
    if host_bus and bus == host_bus:
        raise SystemExit("--inner-driver: refusing to reuse the host session bus")


def run_driver() -> None:
    """Inner side of the isolated end-to-end probe (runs under dbus-run-session)."""
    validate_sandbox_env()
    config = json.loads(Path(os.environ["END4_BRIDGE_DRIVER_CONFIG"]).read_text())
    output = Path(os.environ[DRIVER_RESULT_ENV])
    launcher = config["launcher"]
    runtime = Path(os.environ["XDG_RUNTIME_DIR"]) / "end4-kde"
    socket_path = str(runtime / "bridge.sock")
    state_path = runtime / "state.json"
    data_home = Path(os.environ["XDG_DATA_HOME"])
    script = data_home / INSTALLED_SCRIPT_SUFFIX
    script.parent.mkdir(parents=True, exist_ok=True)
    script.write_text("// e2e\n")

    result = {"errors": [], "pushes": [], "messages": {}}
    daemon = subprocess.Popen(
        [*launcher, "daemon"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if Path(socket_path).exists():
                break
            if daemon.poll() is not None:
                break
            time.sleep(0.05)
        result["socketReady"] = Path(socket_path).exists()
        result["daemonAlive"] = daemon.poll() is None
        if not result["socketReady"]:
            result["errors"].append(
                f"daemon exited early: {daemon.communicate(timeout=5)}"
            )
            output.write_text(json.dumps(result))
            return

        owner = _busctl("status", "org.end4.KWinBridge")
        result["nameOwned"] = owner.returncode == 0
        result["ownerOutput"] = owner.stdout
        result["rssKb"] = _rss_kb(daemon.pid)

        # One-shot CLI before any state is cached: the CLI exits as soon as a
        # line contains "state", so an empty cache is what exercises the ack.
        for label, command in (("cliPing", "ping"), ("cliState", "state")):
            completed = subprocess.run(
                [*launcher, command], capture_output=True, text=True, timeout=30
            )
            result[label] = {
                "rc": completed.returncode,
                "stdout": completed.stdout,
                "stderr": completed.stderr,
            }

        client = _connect(socket_path)
        try:
            for push in config["pushes"]:
                called = _busctl(
                    "call",
                    "org.end4.KWinBridge",
                    "/State",
                    "org.end4.KWinBridge",
                    "PushState",
                    "s",
                    push["input"],
                )
                entry = {"name": push["name"], "rc": called.returncode}
                if called.returncode != 0:
                    entry["stderr"] = called.stderr
                lines = _read_lines(client, 1.0, stop_after=1)
                entry["message"] = json.loads(lines[0]) if lines else None
                entry["stateFile"] = (
                    state_path.read_text() if state_path.exists() else None
                )
                result["pushes"].append(entry)

            # Duplicate snapshot must not emit (frozen dedupe semantics).
            last = config["pushes"][-1]["input"]
            _busctl(
                "call",
                "org.end4.KWinBridge",
                "/State",
                "org.end4.KWinBridge",
                "PushState",
                "s",
                last,
            )
            result["duplicateLines"] = _read_lines(client, 0.6)

            # Non-object state must fail the D-Bus call, not crash the daemon.
            result["nonObjectPushRc"] = _busctl(
                "call",
                "org.end4.KWinBridge",
                "/State",
                "org.end4.KWinBridge",
                "PushState",
                "s",
                "[]",
            ).returncode
            result["aliveAfterNonObject"] = daemon.poll() is None

            for _ in range(2):
                _busctl(
                    "call",
                    "org.end4.KWinBridge",
                    "/State",
                    "org.end4.KWinBridge",
                    "ShortcutPressed",
                    "s",
                    "launcher",
                )
                time.sleep(0.05)
            result["messages"]["shortcut"] = _read_lines(client, 0.8)

            _busctl(
                "call",
                "org.end4.KWinBridge",
                "/State",
                "org.end4.KWinBridge",
                "WindowActivated",
                "s",
                "123",
            )
            result["messages"]["windowActivated"] = _read_lines(client, 1.0, stop_after=1)
        finally:
            client.close()

        command_client = _connect(socket_path)
        try:
            # A fresh client receives the cached (sorted) state first.
            result["messages"]["replay"] = _read_lines(command_client, 1.0, stop_after=1)
            command_client.sendall(b'{"cmd":"ping"}\n')
            result["messages"]["ping"] = _read_lines(command_client, 1.5, stop_after=1)
            command_client.sendall(b'{"cmd":"nope"}\n')
            result["messages"]["unknown"] = _read_lines(command_client, 1.5, stop_after=1)
            command_client.sendall(b'{"cmd":"focusWindow","id":"1"}\n')
            result["messages"]["focusWindow"] = _read_lines(command_client, 2.5, stop_after=1)
        finally:
            command_client.close()

        if config.get("exercise_aliases"):
            alias = _connect(socket_path)
            try:
                result["messages"]["aliasReplay"] = _read_lines(alias, 1.0, stop_after=1)
                _busctl(
                    "call",
                    "org.end4.KWinBridge",
                    "/State",
                    "org.end4.KWinBridge",
                    "Update",
                    "s",
                    json.dumps({"windows": [], "desktops": [], "activeDesktopIndex": 1}),
                )
                result["messages"]["updateAlias"] = _read_lines(alias, 1.5, stop_after=1)
                _busctl(
                    "call",
                    "org.end4.KWinBridge",
                    "/State",
                    "org.end4.KWinBridge",
                    "Shortcut",
                    "s",
                    "overview",
                )
                result["messages"]["shortcutAlias"] = _read_lines(alias, 1.5, stop_after=1)
            finally:
                alias.close()
    finally:
        if daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=5)
        stdout, stderr = daemon.communicate(timeout=5)
        result["daemonStdout"] = stdout
        result["daemonStderr"] = stderr
        output.write_text(json.dumps(result, indent=2))


# ---------------------------------------------------------------------------
# 4. Rust binary parity / isolated end-to-end
# ---------------------------------------------------------------------------


class EndToEndHarness:
    """Runs one daemon implementation in a throwaway dbus/XDG sandbox."""

    def __init__(self, launcher, *, aliases: bool = False):
        self.launcher = list(launcher)
        self.aliases = aliases

    def run(self, timeout: int = 120):
        sandbox = Path(tempfile.mkdtemp(prefix="end4-bridge-e2e-", dir=SANDBOX_ROOT))
        try:
            runtime = sandbox / "runtime"
            data_home = sandbox / "data"
            for name in ("home", "config", "data", "state", "cache"):
                (sandbox / name).mkdir(parents=True)
            runtime.mkdir(mode=0o700)

            pushes = [
                {"name": case["name"], "input": case["input"]}
                for case in FIXTURE["stateNormalization"]["cases"]
                if "expectParsed" in case
            ]
            config_path = sandbox / "config.json"
            result_path = sandbox / "result.json"
            config_path.write_text(
                json.dumps(
                    {
                        "launcher": self.launcher,
                        "pushes": pushes,
                        "exercise_aliases": self.aliases,
                    }
                )
            )
            env = os.environ.copy()
            env.update(
                {
                    "HOME": str(sandbox / "home"),
                    "XDG_CONFIG_HOME": str(sandbox / "config"),
                    "XDG_DATA_HOME": str(data_home),
                    "XDG_STATE_HOME": str(sandbox / "state"),
                    "XDG_CACHE_HOME": str(sandbox / "cache"),
                    "XDG_RUNTIME_DIR": str(runtime),
                    "END4_BRIDGE_DRIVER_CONFIG": str(config_path),
                    DRIVER_RESULT_ENV: str(result_path),
                }
            )
            for key in ("WAYLAND_DISPLAY", "DISPLAY"):
                env.pop(key, None)
            # The inner driver asserts it is not reusing this address.
            env["END4_BRIDGE_HOST_BUS"] = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
            env.pop("DBUS_SESSION_BUS_ADDRESS", None)

            completed = subprocess.run(
                [
                    "dbus-run-session",
                    "--",
                    sys.executable,
                    str(Path(__file__).resolve()),
                    "--inner-driver",
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=timeout,
            )
            if not result_path.exists():
                raise AssertionError(
                    f"driver produced no result (rc={completed.returncode}):\n"
                    f"stdout={completed.stdout}\nstderr={completed.stderr}"
                )
            result = json.loads(result_path.read_text())
            result["driverStderr"] = completed.stderr
            result["driverRc"] = completed.returncode
            return result, sandbox
        except Exception:
            shutil.rmtree(sandbox, ignore_errors=True)
            raise


class RustBinaryParityTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not RUST_BIN.is_file() or not os.access(RUST_BIN, os.X_OK):
            raise unittest.SkipTest(
                f"missing {RUST_BIN}; run: cargo build --release --manifest-path kde/bridge-rs/Cargo.toml"
            )
        cls.session, cls.sandbox = EndToEndHarness([str(RUST_BIN)], aliases=True).run()

    @classmethod
    def tearDownClass(cls):
        if hasattr(cls, "sandbox"):
            shutil.rmtree(cls.sandbox, ignore_errors=True)

    def test_cli_help_matches_fixture(self):
        result = subprocess.run(
            [str(RUST_BIN), "--help"], capture_output=True, text=True
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, FIXTURE["cli"]["helpText"])

    def test_cli_errors_match_fixture(self):
        for argv, expected in (
            (["--nope"], FIXTURE["cli"]["badFlag"]),
            (["a", "b", "c"], FIXTURE["cli"]["extraPositional"]),
        ):
            with self.subTest(argv=argv):
                result = subprocess.run(
                    [str(RUST_BIN), *argv], capture_output=True, text=True
                )
                self.assertEqual(result.returncode, expected["exitCode"])
                self.assertEqual(result.stderr, expected["stderr"])

    def test_cli_missing_socket(self):
        runtime = tempfile.mkdtemp(prefix="end4-bridge-rs-nosock-", dir=SANDBOX_ROOT)
        try:
            env = {**os.environ, "XDG_RUNTIME_DIR": runtime}
            result = subprocess.run(
                [str(RUST_BIN), "state"], capture_output=True, text=True, env=env
            )
            expected = FIXTURE["cli"]["missingSocket"]["stderr"].replace(
                "{socketPath}", str(Path(runtime) / "end4-kde/bridge.sock")
            )
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stderr.strip(), expected)
        finally:
            shutil.rmtree(runtime, ignore_errors=True)

    def test_daemon_registers_bus_name(self):
        self.assertTrue(self.session["socketReady"], self.session["errors"])
        self.assertTrue(self.session["daemonAlive"])
        self.assertTrue(self.session["nameOwned"], self.session["ownerOutput"])

    def test_state_pushes_match_fixture(self):
        assert_push_sequence(self, self.session)

    def test_duplicate_snapshot_is_suppressed(self):
        self.assertEqual(self.session["duplicateLines"], [])

    def test_non_object_state_fails_but_daemon_survives(self):
        self.assertNotEqual(self.session["nonObjectPushRc"], 0)
        self.assertTrue(self.session["aliveAfterNonObject"])

    def test_shortcut_dedupe_and_events(self):
        shortcuts = self.session["messages"]["shortcut"]
        self.assertEqual(len(shortcuts), 1, shortcuts)
        self.assertEqual(json.loads(shortcuts[0]), {"type": "shortcut", "name": "launcher"})
        events = self.session["messages"]["windowActivated"]
        self.assertEqual(len(events), 1, events)
        self.assertEqual(
            json.loads(events[0]),
            {"type": "event", "name": "windowActivated", "windowId": "123"},
        )

    def test_socket_command_envelopes(self):
        ping = self.session["messages"]["ping"]
        self.assertEqual(json.loads(ping[0]), {"type": "ack", "cmd": "ping", "data": {"pong": True}})
        unknown = json.loads(self.session["messages"]["unknown"][0])
        self.assertEqual(unknown["type"], "error")
        self.assertEqual(unknown["cmd"], "nope")
        self.assertEqual(unknown["error"], "unknown command: nope")
        focus = json.loads(self.session["messages"]["focusWindow"][0])
        self.assertEqual(focus["type"], "error")
        self.assertEqual(focus["cmd"], "focusWindow")

    def test_cached_state_replay_is_sorted(self):
        replay = self.session["messages"]["replay"]
        self.assertEqual(len(replay), 1)
        message = json.loads(replay[0])
        self.assertEqual(message["type"], "state")
        rendered = json.dumps(message["data"])
        self.assertEqual(rendered, json.dumps(json.loads(rendered), sort_keys=True))

    def test_cli_one_shot_against_daemon(self):
        ping = self.session["cliPing"]
        self.assertEqual(ping["rc"], 0, ping["stderr"])
        self.assertIn('"pong":true', ping["stdout"])
        state = self.session["cliState"]
        self.assertEqual(state["rc"], 0, state["stderr"])
        self.assertIn("unknown command: state", state["stdout"])

    def test_rust_only_compat_aliases(self):
        update = self.session["messages"]["updateAlias"]
        self.assertTrue(update, "Update alias produced no state")
        self.assertEqual(json.loads(update[0])["type"], "state")
        shortcut = self.session["messages"]["shortcutAlias"]
        self.assertEqual(len(shortcut), 1)
        self.assertEqual(json.loads(shortcut[0]), {"type": "shortcut", "name": "overview"})


class PythonBinaryEndToEndTest(unittest.TestCase):
    """Same harness against the reference daemon, so the fixture is proven on both."""

    @classmethod
    def setUpClass(cls):
        cls.session, cls.sandbox = EndToEndHarness(
            [sys.executable, str(BRIDGE_PY)], aliases=False
        ).run()

    @classmethod
    def tearDownClass(cls):
        if hasattr(cls, "sandbox"):
            shutil.rmtree(cls.sandbox, ignore_errors=True)

    def test_python_daemon_state_pushes_match_fixture(self):
        assert_push_sequence(self, self.session)

    def test_python_end_to_end_matches_rust_semantics(self):
        self.assertTrue(self.session["nameOwned"], self.session["ownerOutput"])
        self.assertEqual(self.session["duplicateLines"], [])
        self.assertNotEqual(self.session["nonObjectPushRc"], 0)
        shortcuts = self.session["messages"]["shortcut"]
        self.assertEqual(len(shortcuts), 1)
        self.assertEqual(json.loads(shortcuts[0]), {"type": "shortcut", "name": "launcher"})
        ping = json.loads(self.session["messages"]["ping"][0])
        self.assertEqual(ping, {"type": "ack", "cmd": "ping", "data": {"pong": True}})
        unknown = json.loads(self.session["messages"]["unknown"][0])
        self.assertEqual(unknown["error"], "unknown command: nope")
        self.assertIn('"pong"', self.session["cliPing"]["stdout"])
        self.assertIn("unknown command: state", self.session["cliState"]["stdout"])


if __name__ == "__main__" and "--inner-driver" in sys.argv:
    run_driver()
    sys.exit(0)
