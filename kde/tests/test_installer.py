"""Unit tests for the transactional installer (kde/installer) and its CLI.

Every test runs inside a throw-away ``TemporaryDirectory`` with its own
``HOME``/``XDG_*`` roots and a stub ``PATH``; nothing outside the sandbox is
read or written. Run with::

    python3 -m unittest discover -s kde/tests -p 'test_*.py' -q
"""

from __future__ import annotations

import importlib.util
import json
import os
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from dataclasses import replace
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
INSTALLER = ROOT / "kde" / "bin" / "end4-installer"
sys.path.insert(0, str(ROOT))

from kde.installer import backend  # noqa: E402

REQUIRED_STUBS = ("qs", "kwin_wayland", "python3", "qdbus6", "kscreen-doctor", "jq")
OPTIONAL_STUBS = ("cliphist", "wl-paste", "matugen", "wl-copy")
EXTRA_STUBS = ("systemctl", "kwriteconfig6", "pacman", "pkexec")
DRY_RUN_NOISE = ("ReferenceError",)
HAS_RELEASE_PIN = (ROOT / "kde/bridge-rs/release-binary.json").is_file()


def expected_rust_package():
    """Pinned checkouts install the verified ELF; source checkouts need Rust."""
    return () if HAS_RELEASE_PIN else ("rust",)


def _write_executable(path: Path, body: str = "#!/bin/sh\nexit 0\n") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


class Sandbox:
    """Isolated InstallEnv plus a stub tool directory."""

    def __init__(self, base: Path, with_optional: bool = True, with_cargo: bool = False):
        self.base = base
        self.home = base / "home"
        self.home.mkdir(parents=True, exist_ok=True)
        self.bin = base / "stub-bin"
        self.bin.mkdir(parents=True, exist_ok=True)
        for name in REQUIRED_STUBS + EXTRA_STUBS:
            _write_executable(self.bin / name)
        if with_optional:
            for name in OPTIONAL_STUBS:
                _write_executable(self.bin / name)
        if with_cargo:
            _write_executable(self.bin / "cargo")
        # Distribution gate: sandboxes pretend to be stock Arch Linux.
        self.os_release = base / "os-release"
        self.os_release.write_text(
            'NAME="Arch Linux"\nPRETTY_NAME="Arch Linux"\nID=arch\n', encoding="utf-8"
        )
        self.env = backend.InstallEnv(
            root=str(ROOT),
            home=str(self.home),
            config_home=str(self.home / ".config"),
            data_home=str(self.home / ".local" / "share"),
            state_home=str(base / "state"),
            bin_dir=str(self.home / ".local" / "bin"),
            path=str(self.bin),
            os_release_path=str(self.os_release),
        )

    def snapshot(self) -> dict[str, str]:
        """Relative path -> type/marker for everything under the writable roots."""

        found: dict[str, str] = {}
        for root in (self.home, Path(self.env.state_home)):
            if not root.exists():
                continue
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames.sort()
                for name in sorted(dirnames + filenames):
                    path = Path(dirpath) / name
                    rel = str(path.relative_to(self.base))
                    if path.is_symlink():
                        found[rel] = "link:" + os.readlink(path)
                    elif path.is_dir():
                        found[rel] = "dir"
                    else:
                        found[rel] = "file:" + str(path.stat().st_size)
        return found


class InstallerTestCase(unittest.TestCase):
    with_optional = True
    with_cargo = False

    def make_sandbox(self, **kwargs) -> Sandbox:
        tmp = tempfile.TemporaryDirectory(prefix="end4-installer-test-", dir="/tmp/opencode")
        self.addCleanup(tmp.cleanup)
        kwargs.setdefault("with_optional", self.with_optional)
        kwargs.setdefault("with_cargo", self.with_cargo)
        self._tmpdir = tmp  # keep the reference alive for the whole test
        return Sandbox(Path(tmp.name), **kwargs)

    def install(self, sandbox: Sandbox, **kwargs):
        plan = backend.build_plan(sandbox.env, build_rust=False, **kwargs)
        return plan, backend.execute_plan(sandbox.env, plan)


class PreflightTests(InstallerTestCase):
    def test_preflight_reports_required_and_optional_tools(self):
        sandbox = self.make_sandbox()
        report = backend.preflight(sandbox.env)
        self.assertTrue(report.ok, report.issues)
        self.assertEqual(report.missing_required, ())
        by_name = {check.name: check for check in report.tools}
        for name in REQUIRED_STUBS:
            self.assertTrue(by_name[name].found, name)
            self.assertTrue(by_name[name].required)
        # cava is optional and intentionally absent on the host.
        self.assertIn("cava", {check.name for check in report.tools})
        self.assertFalse(by_name["cava"].required)
        self.assertFalse(report.installed)

    def test_preflight_flags_missing_required_tool(self):
        sandbox = self.make_sandbox()
        (sandbox.bin / "qdbus6").unlink()
        report = backend.preflight(sandbox.env)
        self.assertFalse(report.ok)
        self.assertIn("qdbus6", report.missing_required)
        self.assertTrue(any("missing required tools" in issue for issue in report.issues))

    def test_preflight_recognises_existing_installation(self):
        sandbox = self.make_sandbox()
        link = Path(sandbox.env.config_home) / "quickshell" / "end4-pC"
        link.parent.mkdir(parents=True)
        link.symlink_to(ROOT / "shell")
        report = backend.preflight(sandbox.env)
        self.assertTrue(report.installed)
        self.assertEqual(report.config_link, str(ROOT / "shell"))

    def test_preflight_detects_foreign_config_path(self):
        sandbox = self.make_sandbox()
        link = Path(sandbox.env.config_home) / "quickshell" / "end4-pC"
        link.parent.mkdir(parents=True)
        link.symlink_to("/tmp/elsewhere")
        report = backend.preflight(sandbox.env)
        self.assertFalse(report.installed)
        self.assertTrue(any("points elsewhere" in issue for issue in report.issues))


class PackageProvisioningTests(InstallerTestCase):
    def test_preflight_provisions_jq_for_online_presets(self):
        sandbox = self.make_sandbox()
        (sandbox.bin / "jq").unlink()
        report = backend.preflight(sandbox.env)
        self.assertIn("jq", report.missing_required)
        self.assertIn("jq", report.missing_packages)

    def test_preflight_maps_missing_tools_to_official_packages(self):
        sandbox = self.make_sandbox(with_optional=False)
        report = backend.preflight(sandbox.env)
        self.assertTrue(report.arch)
        for package in (*expected_rust_package(), "cliphist", "wl-clipboard", "cava", "matugen"):
            self.assertIn(package, report.missing_packages)
        self.assertEqual("rust" in report.missing_packages, not HAS_RELEASE_PIN)
        self.assertIn("missing Arch packages", "\n".join(report.issues))

    def test_preflight_os_release_symlink_to_usr_lib(self):
        # Stock Arch (and this host): /etc/os-release -> /usr/lib/os-release.
        if not os.path.exists("/usr/lib/os-release"):
            self.skipTest("/usr/lib/os-release unavailable")
        sandbox = self.make_sandbox()
        link = sandbox.base / "os-release-link"
        link.symlink_to("/usr/lib/os-release")
        env = replace(sandbox.env, os_release_path=str(link))
        distro_id = backend._os_release_id(env)
        self.assertTrue(distro_id)
        expected = next(
            line[3:].strip().strip('"')
            for line in Path("/usr/lib/os-release").read_text(encoding="utf-8").splitlines()
            if line.startswith("ID=")
        )
        self.assertEqual(distro_id, expected)

    def test_preflight_missing_required_tool_maps_package(self):
        sandbox = self.make_sandbox()
        (sandbox.bin / "kscreen-doctor").unlink()
        report = backend.preflight(sandbox.env)
        self.assertIn("libkscreen", report.missing_packages)
        self.assertIn("kscreen-doctor", report.missing_required)
        self.assertFalse(report.ok)

    # Distribution-gate fixtures: os-release texts per distro. Only the
    # stock-Arch shape (Arch VM: /etc/os-release -> ../usr/lib/os-release)
    # and the CachyOS shape (host: regular /etc/os-release, ID=cachyos,
    # ID_LIKE=arch) are live-verified in this repo; the others pin the
    # parser/gate logic (exact arch token in ID_LIKE), not a live install.
    ARCH_FIXTURES = {
        "arch": 'NAME="Arch Linux"\nID=arch\n',
        "cachyos": 'NAME="CachyOS Linux"\nID=cachyos\nID_LIKE=arch\n',
        "endeavouros": 'NAME="EndeavourOS"\nID=endeavouros\nID_LIKE=arch\n',
        "manjaro": 'NAME="Manjaro Linux"\nID=manjaro\nID_LIKE=arch\n',
        "garuda": 'NAME="Garuda Linux"\nID=garuda\nID_LIKE="arch"\n',
        "multi-token-hooks": 'NAME="Hooked"\nID=hookedos\nID_LIKE="debian arch"\n',
    }
    NON_ARCH_FIXTURES = {
        "debian": 'NAME="Debian GNU/Linux"\nID=debian\n',
        "fedora": 'NAME="Fedora Linux"\nID=fedora\n',
        "substring-id-like": 'NAME="Not Arch"\nID=someos\nID_LIKE=archlinux\n',
        "hyphenated-token": 'NAME="Not Arch"\nID=someos\nID_LIKE="arch-based"\n',
        "no-id": 'NAME="Mystery"\n',
    }

    def _os_release_env(self, sandbox, text, name="os-release-fake"):
        fake = sandbox.base / name
        fake.write_text(text, encoding="utf-8")
        return replace(sandbox.env, os_release_path=str(fake))

    def test_preflight_arch_derivatives_are_supported(self):
        for distro, text in self.ARCH_FIXTURES.items():
            with self.subTest(distro=distro):
                sandbox = self.make_sandbox()
                env = self._os_release_env(sandbox, text)
                report = backend.preflight(env)
                self.assertTrue(report.arch, report.issues)
                self.assertTrue(report.ok, report.issues)
                self.assertTrue(report.pacman.endswith("/pacman"), report.pacman)
                expected_id = next(
                    line.split("=", 1)[1].strip().strip('"')
                    for line in text.splitlines()
                    if line.startswith("ID=")
                )
                self.assertEqual(report.distro_id, expected_id)
                if expected_id != "arch":
                    self.assertIn("arch", report.id_like)

    def test_preflight_derivative_still_maps_missing_packages(self):
        sandbox = self.make_sandbox(with_optional=False)
        env = self._os_release_env(sandbox, self.ARCH_FIXTURES["cachyos"])
        report = backend.preflight(env)
        self.assertTrue(report.arch)
        for package in (*expected_rust_package(), "cliphist", "wl-clipboard", "cava", "matugen"):
            self.assertIn(package, report.missing_packages)
        self.assertEqual("rust" in report.missing_packages, not HAS_RELEASE_PIN)
        self.assertIn("missing Arch packages", "\n".join(report.issues))

    def test_install_missing_packages_on_derivative_uses_fixed_argv(self):
        sandbox = self.make_sandbox(with_optional=False)
        env = self._os_release_env(sandbox, self.ARCH_FIXTURES["endeavouros"])
        completed = subprocess.CompletedProcess(args=(), returncode=0, stdout="done", stderr="")
        with mock.patch("subprocess.run", return_value=completed) as run:
            result = backend.install_missing_packages(env)
        self.assertTrue(result.ok)
        argv = run.call_args[0][0]
        self.assertTrue(argv[0].endswith("/pkexec"), argv)
        self.assertTrue(argv[1].endswith("/pacman"), argv)
        self.assertEqual(argv[2:5], ("-S", "--needed", "--noconfirm"))
        for forbidden in ("-Sy", "-Syu", "-u", "-R", "--upgrade"):
            self.assertNotIn(forbidden, argv)

    def test_preflight_non_arch_is_blocked(self):
        for distro, text in self.NON_ARCH_FIXTURES.items():
            with self.subTest(distro=distro):
                sandbox = self.make_sandbox()
                env = self._os_release_env(sandbox, text)
                report = backend.preflight(env)
                self.assertFalse(report.arch)
                self.assertFalse(report.ok)
                self.assertEqual(report.missing_packages, ())
                self.assertTrue(
                    any("unsupported distribution" in issue for issue in report.issues),
                    report.issues,
                )

    def test_preflight_arch_without_real_pacman_is_blocked(self):
        sandbox = self.make_sandbox(with_optional=False)
        env = self._os_release_env(sandbox, self.ARCH_FIXTURES["cachyos"])
        (sandbox.bin / "pacman").unlink()
        report = backend.preflight(env)
        self.assertFalse(report.arch)
        self.assertFalse(report.ok)
        self.assertEqual(report.pacman, "")
        self.assertEqual(report.missing_packages, ())
        self.assertTrue(any("no real pacman" in issue for issue in report.issues), report.issues)
        with mock.patch("subprocess.run") as run:
            with self.assertRaises(backend.InstallerError):
                backend.install_missing_packages(env)
        run.assert_not_called()

    def test_preflight_os_release_symlink_elsewhere_is_unread(self):
        # Only the canonical /usr/lib/os-release target may be followed; a
        # symlink to an arbitrary file must not smuggle in ID=arch.
        sandbox = self.make_sandbox()
        target = sandbox.base / "os-release-target"
        target.write_text('NAME="Arch Linux"\nID=arch\nID_LIKE=arch\n', encoding="utf-8")
        link = sandbox.base / "os-release-link-elsewhere"
        link.symlink_to(target)
        env = replace(sandbox.env, os_release_path=str(link))
        self.assertEqual(backend._os_release_id(env), "")
        self.assertEqual(backend._os_release_id_like(env), ())
        report = backend.preflight(env)
        self.assertFalse(report.arch)
        self.assertFalse(report.ok)

    def test_os_release_id_like_parsing(self):
        sandbox = self.make_sandbox()
        quoted = self._os_release_env(sandbox, 'ID_LIKE="debian arch"\nID="x"\n', "osr-quoted")
        self.assertEqual(backend._os_release_id_like(quoted), ("debian", "arch"))
        self.assertEqual(backend._os_release_id(quoted), "x")
        bare = self._os_release_env(sandbox, "ID=arch\n", "osr-bare")
        self.assertEqual(backend._os_release_id_like(bare), ())
        self.assertEqual(backend._os_release_id(bare), "arch")

    def test_build_package_argv_is_fixed_and_validated(self):
        sandbox = self.make_sandbox(with_optional=False)
        argv = backend.build_package_install_argv(sandbox.env, ("rust", "cava"))
        self.assertTrue(argv[0].endswith("/pkexec"), argv)
        self.assertTrue(argv[1].endswith("/pacman"), argv)
        self.assertEqual(argv[2:5], ("-S", "--needed", "--noconfirm"))
        self.assertEqual(argv[5:], ("rust", "cava"))
        for forbidden in ("-Sy", "-Syu", "-u", "-R", "-Rs", "--upgrade"):
            self.assertNotIn(forbidden, argv)
        for bad in (("--noconfirm",), ("evil-pkg",), ("rust;rm -rf /",), ("",)):
            with self.assertRaises(backend.InstallerError):
                backend.build_package_install_argv(sandbox.env, bad)
        with self.assertRaises(backend.InstallerError):
            backend.build_package_install_argv(sandbox.env, ())

    def test_build_package_argv_requires_absolute_pacman_pkexec(self):
        sandbox = self.make_sandbox(with_optional=False)
        empty = sandbox.base / "empty-bin"
        empty.mkdir()
        env = replace(sandbox.env, path=str(empty))
        with self.assertRaises(backend.InstallerError):
            backend.build_package_install_argv(env, ("rust",))

    def test_install_missing_packages_success(self):
        sandbox = self.make_sandbox(with_optional=False)
        before = sandbox.snapshot()
        completed = subprocess.CompletedProcess(args=(), returncode=0, stdout="done", stderr="")
        with mock.patch("subprocess.run", return_value=completed) as run:
            result = backend.install_missing_packages(sandbox.env)
        self.assertTrue(result.ok)
        self.assertEqual("rust" in result.packages, not HAS_RELEASE_PIN)
        argv = run.call_args[0][0]
        self.assertTrue(argv[0].endswith("/pkexec"), argv)
        self.assertTrue(argv[1].endswith("/pacman"), argv)
        self.assertEqual(argv[2:5], ("-S", "--needed", "--noconfirm"))
        self.assertEqual(sandbox.snapshot(), before)

    def test_install_missing_packages_cancel_touches_nothing(self):
        sandbox = self.make_sandbox(with_optional=False)
        before = sandbox.snapshot()
        for code in (126, 127):
            completed = subprocess.CompletedProcess(args=(), returncode=code, stdout="", stderr="")
            with mock.patch("subprocess.run", return_value=completed):
                with self.assertRaises(backend.PackageInstallCancelled):
                    backend.install_missing_packages(sandbox.env)
            self.assertEqual(sandbox.snapshot(), before)
            self.assertFalse(Path(sandbox.env.backup_root).exists())

    def test_install_missing_packages_pacman_failure(self):
        sandbox = self.make_sandbox(with_optional=False)
        completed = subprocess.CompletedProcess(
            args=(), returncode=1, stdout="", stderr="error: target not found"
        )
        with mock.patch("subprocess.run", return_value=completed):
            with self.assertRaises(backend.PackageInstallFailed) as ctx:
                backend.install_missing_packages(sandbox.env)
        self.assertIn("target not found", str(ctx.exception))

    def test_install_missing_packages_non_arch_refused(self):
        sandbox = self.make_sandbox(with_optional=False)
        fake = sandbox.base / "os-release-other"
        fake.write_text('NAME="Other"\nID=other\n', encoding="utf-8")
        env = replace(sandbox.env, os_release_path=str(fake))
        with mock.patch("subprocess.run") as run:
            with self.assertRaises(backend.InstallerError):
                backend.install_missing_packages(env)
        run.assert_not_called()

    def test_install_missing_packages_nothing_missing(self):
        sandbox = self.make_sandbox(with_cargo=True)
        # Simulate a fully provisioned host, including the optional Python module.
        _write_executable(sandbox.bin / "cava")
        with mock.patch("importlib.util.find_spec", return_value=object()):
            with mock.patch("subprocess.run") as run:
                result = backend.install_missing_packages(sandbox.env)
        self.assertTrue(result.ok)
        self.assertEqual(result.packages, ())
        run.assert_not_called()


class PlanTests(InstallerTestCase):
    def test_plan_is_deterministic_and_writes_nothing(self):
        sandbox = self.make_sandbox()
        before = sandbox.snapshot()
        first = backend.build_plan(sandbox.env, build_rust=False)
        second = backend.build_plan(sandbox.env, build_rust=False)
        self.assertEqual(first, second)
        self.assertGreater(len(first), 20)
        self.assertEqual(sandbox.snapshot(), before, "planning must not create files")
        self.assertFalse(Path(sandbox.env.config_home).exists())
        self.assertFalse(Path(sandbox.env.state_home).exists())

    def test_plan_matches_managed_artifacts(self):
        sandbox = self.make_sandbox()
        plan = backend.build_plan(sandbox.env, build_rust=False)
        targets = {step.target for step in plan}
        for relative in (
            ".config/quickshell/end4-pC",
            ".local/bin/end4-kwin-bridge",
            ".local/bin/end4-session",
            ".local/bin/hyprctl",
            ".local/bin/end4-plasma-settings",
            ".local/share/kwin/scripts/end4-pc-bridge/metadata.json",
            ".local/share/kwin/scripts/end4-pc-bridge/contents/code/main.js",
            ".config/autostart/end4-pC.desktop",
            ".config/systemd/user/end4-kwin-bridge.service",
            ".config/systemd/user/app-end4\\x2dpC@autostart.service.d/killmode.conf",
        ):
            self.assertIn(str(sandbox.home / relative), targets, relative)
        # No dedicated login session and no plasmashell-suppression drop-in:
        # install activates inside the running Plasma session and persists only
        # through the XDG autostart entry.
        self.assertNotIn(str(sandbox.home / ".local/share/wayland-sessions/end4-pC.desktop"), targets)
        self.assertNotIn(
            str(
                sandbox.home
                / ".config/systemd/user/plasma-plasmashell.service.d/end4-session.conf"
            ),
            targets,
        )
        symlinks = [step for step in plan if step.kind == "symlink"]
        self.assertEqual([step.target for step in symlinks], [str(sandbox.home / ".config/quickshell/end4-pC")])
        self.assertEqual(symlinks[0].source, str(ROOT / "shell"))
        # install.sh runs these commands; they are argv-only and never planned as shell strings.
        commands = [step.argv for step in plan if step.kind == "run"]
        self.assertIn(("systemctl", "--user", "daemon-reload"), commands)
        self.assertIn(("systemctl", "--user", "enable", "--now", "end4-kwin-bridge.service"), commands)
        self.assertTrue(any(argv and argv[0].endswith("kwriteconfig6") for argv in commands))
        for step in plan:
            if step.kind == "run":
                self.assertIsInstance(step.argv, tuple)
                self.assertTrue(all(isinstance(part, str) for part in step.argv))

    def test_plan_toggles(self):
        sandbox = self.make_sandbox()
        plan = backend.build_plan(sandbox.env, build_rust=False)
        autostart = str(sandbox.home / ".config/autostart/end4-pC.desktop")
        self.assertIn(autostart, {step.target for step in plan})

        # A headless run installs files only; a Wayland caller also gets the
        # focused activation transaction at the end of the plan.
        headless = backend.build_plan(sandbox.env, build_rust=False)
        graphical = backend.build_plan(
            replace(sandbox.env, wayland_display="wayland-test"), build_rust=False
        )
        self.assertEqual(len(graphical), len(headless) + 3)
        self.assertEqual(graphical[-3].kind, "run")
        self.assertEqual(
            graphical[-3].argv,
            (sandbox.env.which("systemctl"), "--user", "stop", "plasma-plasmashell.service"),
        )
        self.assertEqual(graphical[-3].undo_kind, backend.UNDO_PLASMA_STOP)
        self.assertEqual(
            graphical[-2].argv,
            (sandbox.env.which("systemctl"), "--user", "set-environment", "END4_SESSION=1"),
        )
        self.assertEqual(graphical[-2].undo_kind, backend.UNDO_END4_SESSION_SET)
        self.assertEqual(
            graphical[-1].argv, (os.path.join(sandbox.env.bin_dir, "end4-session"), "--shell-only")
        )
        self.assertEqual(graphical[-1].undo_kind, backend.UNDO_SHELL_START)

        with_rust_plan = backend.build_plan(sandbox.env, build_rust=True)
        self.assertNotIn("cargo", {step.tool for step in with_rust_plan})
        rust_sandbox = self.make_sandbox(with_cargo=True)
        # This assertion covers the development checkout, not the release path.
        with mock.patch.object(backend, "release_bridge", return_value=None):
            rust_plan = backend.build_plan(rust_sandbox.env, build_rust=True)
        self.assertIn("cargo", {step.tool for step in rust_plan})
        bridge_steps = [s for s in rust_plan if s.target.endswith("/end4-kwin-bridge")]
        self.assertEqual(len(bridge_steps), 1)
        self.assertEqual(Path(bridge_steps[0].source).name, "end4-kwin-bridge")
        self.assertIn("target/release", bridge_steps[0].source)
        self.assertTrue(bridge_steps[0].fallback_source.endswith("end4-kwin-bridge"))

    def test_repair_forces_every_file_step(self):
        sandbox = self.make_sandbox()
        install = backend.build_plan(sandbox.env, mode="install", build_rust=False)
        repair = backend.build_plan(sandbox.env, mode="repair", build_rust=False)
        self.assertEqual(len(install), len(repair))
        self.assertFalse(any(step.force for step in install if step.kind == "copy_file"))
        self.assertTrue(all(step.force for step in repair if step.kind == "copy_file"))
        with self.assertRaises(backend.InstallerError):
            backend.build_plan(sandbox.env, mode="bogus")

    def test_plan_requires_complete_checkout(self):
        sandbox = self.make_sandbox()
        broken = backend.InstallEnv(
            root=str(sandbox.base / "missing-checkout"),
            home=sandbox.env.home,
            config_home=sandbox.env.config_home,
            data_home=sandbox.env.data_home,
            state_home=sandbox.env.state_home,
            bin_dir=sandbox.env.bin_dir,
            path=sandbox.env.path,
        )
        with self.assertRaises(backend.InstallerError):
            backend.build_plan(broken, build_rust=False)


class InstallTests(InstallerTestCase):
    def test_install_creates_exact_artifacts_and_manifest(self):
        sandbox = self.make_sandbox()
        plan, result = self.install(sandbox)

        self.assertTrue(result.backup_id)
        manifest = Path(result.manifest_path)
        self.assertTrue(manifest.is_file())
        self.assertEqual(stat.S_IMODE(manifest.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(manifest.parent.stat().st_mode), 0o700)

        data = json.loads(manifest.read_text())
        self.assertTrue(data["completed"])
        self.assertFalse(data["rolled_back"])
        self.assertEqual(len(data["entries"]), len(plan))
        self.assertEqual(data["bin_dir"], sandbox.env.bin_dir)
        ids = [entry["step_id"] for entry in data["entries"]]
        self.assertEqual(len(ids), len(set(ids)), "step ids must be unique")

        for name in backend.BIN_SCRIPTS + ("end4-kwin-bridge", "end4-session"):
            installed = Path(sandbox.env.bin_dir) / name
            self.assertTrue(installed.is_file(), name)
            self.assertEqual(stat.S_IMODE(installed.stat().st_mode), 0o755, name)
            self.assertEqual(
                installed.read_bytes(),
                (ROOT / "kde" / "bin" / name).read_bytes(),
                f"{name} must be installed byte-for-byte",
            )

        for relative in ("metadata.json", "contents/code/main.js"):
            installed = Path(sandbox.env.data_home) / "kwin" / "scripts" / "end4-pc-bridge" / relative
            self.assertEqual(stat.S_IMODE(installed.stat().st_mode), 0o644)
            self.assertEqual(
                installed.read_bytes(),
                (ROOT / "kde" / "kwin" / "end4-pc-bridge" / relative).read_bytes(),
            )

        link = Path(sandbox.env.config_home) / "quickshell" / "end4-pC"
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.resolve(), (ROOT / "shell").resolve())

        unit = Path(sandbox.env.config_home) / "systemd" / "user" / "end4-kwin-bridge.service"
        self.assertIn("%h/.local/bin/end4-kwin-bridge daemon", unit.read_text())
        self.assertEqual(stat.S_IMODE(unit.stat().st_mode), 0o644)

        dropin = (
            Path(sandbox.env.config_home)
            / "systemd"
            / "user"
            / "app-end4\\x2dpC@autostart.service.d"
            / "killmode.conf"
        )
        self.assertEqual(
            dropin.read_bytes(),
            (ROOT / "kde" / "systemd" / "user" / "app-end4\\x2dpC@autostart.service.d" / "killmode.conf").read_bytes(),
        )
        self.assertFalse(
            (Path(sandbox.env.config_home) / "systemd" / "user" / "plasma-plasmashell.service.d").exists()
        )
        self.assertFalse((Path(sandbox.env.data_home) / "wayland-sessions").exists())

        autostart = (Path(sandbox.env.config_home) / "autostart" / "end4-pC.desktop").read_text()
        self.assertIn(f"Exec={sandbox.env.bin_dir}/end4-session --shell-only", autostart)
        self.assertIn("OnlyShowIn=KDE;", autostart)

        self.assertGreater(result.executed, 15)
        self.assertGreater(result.unchanged, 0)  # bin dir was created by the bridge copy first
        # run_commands defaults to False: external commands are recorded but not executed.
        self.assertGreater(result.skipped, 0)
        self.assertEqual({cmd["skipped"] for cmd in data["commands"]}, {True})

    def test_second_install_is_idempotent(self):
        sandbox = self.make_sandbox()
        plan, first = self.install(sandbox)
        _, second = self.install(sandbox)
        self.assertGreater(second.unchanged, first.unchanged)
        self.assertEqual(second.executed, sum(1 for s in plan if s.kind != "run") - second.unchanged)
        for name in backend.BIN_SCRIPTS:
            self.assertTrue((Path(sandbox.env.bin_dir) / name).is_file())

    def test_failure_mid_plan_rolls_back_every_step(self):
        sandbox = self.make_sandbox()
        bin_dir = Path(sandbox.env.bin_dir)
        bin_dir.mkdir(parents=True)
        config = Path(sandbox.env.config_home)
        systemd = config / "systemd" / "user"
        systemd.mkdir(parents=True)

        old_binary = bin_dir / "hyprctl"
        old_binary.write_bytes(b"OLD-HYPR-BINARY\n")
        old_binary.chmod(0o600)
        old_unit = systemd / "end4-kwin-bridge.service"
        old_unit.write_bytes(b"[Unit]\nDescription=old unit\n")
        old_unit.chmod(0o644)
        old_killmode = systemd / "app-end4\\x2dpC@autostart.service.d" / "killmode.conf"
        old_killmode.parent.mkdir(parents=True)
        old_killmode.write_bytes(b"[Service]\nKillMode=mixed\n")
        old_killmode.chmod(0o600)
        old_link = config / "quickshell" / "end4-pC"
        old_link.parent.mkdir(parents=True)
        old_link.symlink_to("/tmp/previous-shell")
        untouched = config / "autostart" / "end4-pC.desktop"
        untouched.parent.mkdir(parents=True)
        untouched.write_bytes(b"UNTOUCHED\n")

        plan = backend.build_plan(sandbox.env, build_rust=False)
        fail_target = str(config / "autostart" / "end4-pC.desktop")
        real_apply = backend._apply_step

        def failing_apply(env, step, entry, run_commands):
            if step.target == fail_target:
                raise OSError("injected failure while writing the autostart entry")
            return real_apply(env, step, entry, run_commands)

        with mock.patch.object(backend, "_apply_step", side_effect=failing_apply):
            with self.assertRaises(backend.ExecutionError) as caught:
                backend.execute_plan(sandbox.env, plan)

        error = caught.exception
        self.assertEqual(error.step.target, fail_target)
        self.assertIn("injected failure", str(error.cause))
        self.assertTrue(error.rollback.ok, error.rollback.errors)
        self.assertEqual(error.rollback.errors, ())

        # Pre-existing files come back byte-for-byte, with their original modes.
        self.assertEqual(old_binary.read_bytes(), b"OLD-HYPR-BINARY\n")
        self.assertEqual(stat.S_IMODE(old_binary.stat().st_mode), 0o600)
        self.assertEqual(old_unit.read_bytes(), b"[Unit]\nDescription=old unit\n")
        self.assertEqual(old_killmode.read_bytes(), b"[Service]\nKillMode=mixed\n")
        self.assertEqual(stat.S_IMODE(old_killmode.stat().st_mode), 0o600)
        self.assertEqual(os.readlink(old_link), "/tmp/previous-shell")
        self.assertEqual(untouched.read_bytes(), b"UNTOUCHED\n")

        # Everything created before the failure is gone again.
        for name in backend.BIN_SCRIPTS + ("end4-kwin-bridge", "end4-session"):
            path = bin_dir / name
            if path.name == "hyprctl":
                continue
            self.assertFalse(os.path.lexists(path), name)
        self.assertFalse((Path(sandbox.env.data_home) / "kwin").exists())
        self.assertFalse((Path(sandbox.env.data_home) / "wayland-sessions" / "end4-pC.desktop").exists())

        data = json.loads((Path(sandbox.env.backup_root) / error.backup_id / "manifest.json").read_text())
        self.assertTrue(data["rolled_back"])
        self.assertFalse(data["completed"])
        self.assertEqual(data["rollback"]["ok"], True)
        self.assertIn(data["failed_step"], [entry["step_id"] for entry in data["entries"]])
        self.assertIn("injected failure", data["failed_error"])
        # No empty sandbox directories are left behind from created parents.
        self.assertTrue(old_binary.exists())

    def test_execute_empty_plan_is_a_noop(self):
        sandbox = self.make_sandbox()
        result = backend.execute_plan(sandbox.env, [])
        self.assertEqual(result.backup_id, "")
        self.assertFalse(Path(sandbox.env.state_home).exists())


class RollbackTests(InstallerTestCase):
    def test_rollback_backup_restores_previous_state(self):
        sandbox = self.make_sandbox()
        bin_dir = Path(sandbox.env.bin_dir)
        bin_dir.mkdir(parents=True)
        previous = bin_dir / "end4-color-pick"
        previous.write_bytes(b"# previous helper\n")
        previous.chmod(0o700)

        _, result = self.install(sandbox)
        self.assertNotEqual(previous.read_bytes(), b"# previous helper\n")

        rollback = backend.rollback_backup(sandbox.env, result.backup_id)
        self.assertTrue(rollback.ok, rollback.errors)
        self.assertGreaterEqual(rollback.restored, 1)  # the displaced helper
        self.assertEqual(previous.read_bytes(), b"# previous helper\n")
        self.assertEqual(stat.S_IMODE(previous.stat().st_mode), 0o700)
        self.assertFalse(os.path.lexists(Path(sandbox.env.config_home) / "quickshell" / "end4-pC"))
        self.assertFalse((bin_dir / "end4-session").exists())
        self.assertFalse((Path(sandbox.env.config_home) / "autostart" / "end4-pC.desktop").exists())

        with self.assertRaises(backend.InstallerError):
            backend.rollback_backup(sandbox.env, result.backup_id)
        with self.assertRaises(backend.InstallerError):
            backend.rollback_backup(sandbox.env, "../escape")

    def test_upgrade_rollback_restores_previous_version_then_uninstall_restores_user(self):
        for original in ("absent", "file", "link"):
            with self.subTest(original=original):
                sandbox = self.make_sandbox()
                target = Path(sandbox.env.bin_dir) / "helper"
                target.parent.mkdir(parents=True)
                if original == "file":
                    target.write_bytes(b"user")
                    target.chmod(0o600)
                elif original == "link":
                    target.symlink_to("user-link")
                step = backend.PlanStep("A", "write_file", "version A", target=str(target),
                                        content=b"A", mode=0o701)
                backend.execute_plan(sandbox.env, [step])
                b = replace(step, step_id="B", content=b"B", mode=0o700)
                upgrade = backend.execute_plan(sandbox.env, [b])
                c = replace(step, step_id="C", kind="symlink", source="managed-link")
                third = backend.execute_plan(sandbox.env, [c])
                self.assertTrue(backend.rollback_backup(sandbox.env, third.backup_id).ok)
                self.assertEqual(target.read_bytes(), b"B")
                self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o700)
                self.assertTrue(backend.rollback_backup(sandbox.env, upgrade.backup_id).ok)
                self.assertEqual(target.read_bytes(), b"A")
                self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o701)
                backend.uninstall(sandbox.env)
                if original == "file":
                    self.assertEqual(target.read_bytes(), b"user")
                    self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)
                elif original == "link":
                    self.assertEqual(os.readlink(target), "user-link")
                else:
                    self.assertFalse(os.path.lexists(target))

    def test_failed_upgrade_restores_immediate_link(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "link"
        a = backend.PlanStep("A", "symlink", "A", target=str(target), source="a")
        backend.execute_plan(sandbox.env, [a])
        with self.assertRaises(backend.ExecutionError) as raised:
            backend.execute_plan(sandbox.env, [
                replace(a, step_id="B", kind="write_file", content=b"B"),
                backend.PlanStep("fail", "copy_file", "missing source",
                                 source=str(sandbox.base / "missing"), target=str(target)),
            ])
        self.assertTrue(raised.exception.rollback.ok)
        self.assertEqual(os.readlink(target), "a")

    def test_old_upgrade_without_immediate_snapshot_is_not_undone_by_guessing(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "helper"
        a = backend.PlanStep("A", "write_file", "A", target=str(target), content=b"A")
        backend.execute_plan(sandbox.env, [a])
        b = backend.execute_plan(sandbox.env, [replace(a, step_id="B", content=b"B")])
        manifest = backend.load_manifest(sandbox.env, b.backup_id)
        del manifest["entries"][0]["rollback_snapshot"]
        backend._save_manifest(sandbox.env, manifest)
        rollback = backend.rollback_backup(sandbox.env, b.backup_id)
        self.assertFalse(rollback.ok)
        self.assertIn("no immediate rollback snapshot", rollback.errors[0])
        self.assertEqual(target.read_bytes(), b"B")

    def test_upgrade_preserves_user_chmod_as_origin(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "helper"
        a = backend.PlanStep("A", "write_file", "A", target=str(target), content=b"A", mode=0o700)
        backend.execute_plan(sandbox.env, [a])
        target.chmod(0o640)
        backend.execute_plan(sandbox.env, [replace(a, step_id="B", content=b"B")])
        backend.uninstall(sandbox.env)
        self.assertEqual(target.read_bytes(), b"A")
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o640)

    def test_rollback_keeps_modified_artifacts(self):
        sandbox = self.make_sandbox()
        _, result = self.install(sandbox)
        session = Path(sandbox.env.bin_dir) / "end4-session"
        session.write_bytes(b"user edited this helper\n")
        rollback = backend.rollback_backup(sandbox.env, result.backup_id)
        self.assertTrue(rollback.ok, rollback.errors)
        self.assertGreaterEqual(rollback.kept, 1)
        self.assertTrue(session.exists())
        self.assertEqual(session.read_bytes(), b"user edited this helper\n")


class UninstallTests(InstallerTestCase):
    def test_uninstall_restores_prior_symlink_after_repeat_install(self):
        sandbox = self.make_sandbox()
        prior = Path(sandbox.base) / "prior-quickshell"
        prior.mkdir()
        link = Path(sandbox.env.config_home) / "quickshell" / "end4-pC"
        link.parent.mkdir(parents=True)
        link.symlink_to(prior)

        self.install(sandbox)
        self.assertNotEqual(os.readlink(link), str(prior))
        _, second = self.install(sandbox)
        self.assertEqual(second.executed, 0)
        self.assertEqual(os.readlink(link), sandbox.env.shell_dir)

        plan = backend.plan_uninstall(sandbox.env)
        restore = next(step for step in plan if step.target == str(link))
        self.assertEqual(restore.kind, "restore")
        self.assertEqual(restore.original_symlink, str(prior))
        self.assertEqual(restore.expected_link, sandbox.env.shell_dir)

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), str(prior))

        # The uninstall transaction is still reversible.
        rollback = backend.rollback_backup(sandbox.env, result.backup_id)
        self.assertTrue(rollback.ok, rollback.errors)
        self.assertEqual(os.readlink(link), sandbox.env.shell_dir)

    def test_uninstall_restores_prior_file_after_repeat_install(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "hyprctl"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"USER ORIGINAL\n")
        target.chmod(0o600)

        self.install(sandbox)
        self.assertNotEqual(target.read_bytes(), b"USER ORIGINAL\n")
        _, second = self.install(sandbox)
        self.assertEqual(second.executed, 0)
        non_run = [step for step in backend.build_plan(sandbox.env, build_rust=False) if step.kind != "run"]
        self.assertEqual(second.unchanged, len(non_run))

        plan = backend.plan_uninstall(sandbox.env)
        restore = next(step for step in plan if step.target == str(target))
        self.assertEqual(restore.kind, "restore")
        self.assertEqual(restore.original_mode, 0o600)

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertTrue(target.is_file())
        self.assertEqual(target.read_bytes(), b"USER ORIGINAL\n")
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)

    def test_uninstall_restores_prior_user_symlink_after_upgraded_install(self):
        sandbox = self.make_sandbox()
        prior = Path(sandbox.base) / "prior-quickshell"
        prior.mkdir()
        link = Path(sandbox.env.config_home) / "quickshell" / "end4-pC"
        link.parent.mkdir(parents=True)
        link.symlink_to(prior)

        self.install(sandbox)
        self.assertEqual(os.readlink(link), sandbox.env.shell_dir)

        # Version B ships from a different checkout, so the managed link moves.
        upgraded = Path(sandbox.base) / "checkout-v2"
        upgraded.mkdir()
        backend.execute_plan(
            sandbox.env,
            [
                backend.PlanStep(
                    step_id="99-symlink",
                    kind="symlink",
                    description="point at the upgraded checkout",
                    source=str(upgraded),
                    target=str(link),
                )
            ],
        )
        self.assertEqual(os.readlink(link), str(upgraded))

        plan = backend.plan_uninstall(sandbox.env)
        restore = next(step for step in plan if step.target == str(link))
        self.assertEqual(restore.kind, "restore")
        self.assertEqual(restore.original_symlink, str(prior))
        self.assertEqual(restore.expected_link, str(upgraded))

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), str(prior))

        # The uninstall left the user's link in place; a later install must
        # still remember it as the origin instead of the previous artifacts.
        self.install(sandbox)
        self.assertEqual(os.readlink(link), sandbox.env.shell_dir)
        backend.uninstall(sandbox.env)
        self.assertEqual(os.readlink(link), str(prior))

    def test_uninstall_restores_user_file_replaced_by_upgraded_symlink(self):
        sandbox = self.make_sandbox()
        link = Path(sandbox.env.config_home) / "quickshell" / "end4-pC"
        link.parent.mkdir(parents=True)
        link.write_bytes(b"USER FILE AT LINK PATH\n")

        self.install(sandbox)
        self.assertTrue(link.is_symlink())

        upgraded = Path(sandbox.base) / "checkout-v2"
        upgraded.mkdir()
        backend.execute_plan(
            sandbox.env,
            [
                backend.PlanStep(
                    step_id="99-symlink",
                    kind="symlink",
                    description="point at the upgraded checkout",
                    source=str(upgraded),
                    target=str(link),
                )
            ],
        )

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertTrue(link.is_file())
        self.assertEqual(link.read_bytes(), b"USER FILE AT LINK PATH\n")

    def test_uninstall_removes_symlink_whose_provenance_was_absent(self):
        sandbox = self.make_sandbox()
        link = Path(sandbox.env.config_home) / "quickshell" / "end4-pC"

        self.install(sandbox)
        upgraded = Path(sandbox.base) / "checkout-v2"
        upgraded.mkdir()
        backend.execute_plan(
            sandbox.env,
            [
                backend.PlanStep(
                    step_id="99-symlink",
                    kind="symlink",
                    description="point at the upgraded checkout",
                    source=str(upgraded),
                    target=str(link),
                )
            ],
        )

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertFalse(os.path.lexists(link))

    def test_uninstall_restores_user_file_after_upgraded_install(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "hyprctl"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"USER ORIGINAL\n")
        target.chmod(0o600)

        self.install(sandbox)
        version_b = Path(sandbox.base) / "hyprctl-v2"
        version_b.write_bytes(b"managed version B\n")
        backend.execute_plan(
            sandbox.env,
            [
                backend.PlanStep(
                    step_id="99-copy_file",
                    kind="copy_file",
                    description="update the helper",
                    source=str(version_b),
                    target=str(target),
                    mode=0o755,
                )
            ],
        )
        self.assertEqual(target.read_bytes(), b"managed version B\n")

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertEqual(target.read_bytes(), b"USER ORIGINAL\n")
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)

    def test_upgrade_keeps_user_edit_instead_of_restoring_artifact(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "hyprctl"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"USER ORIGINAL\n")

        self.install(sandbox)
        target.write_bytes(b"USER EDIT AFTER INSTALL\n")

        version_b = Path(sandbox.base) / "hyprctl-v2"
        version_b.write_bytes(b"managed version B\n")
        backend.execute_plan(
            sandbox.env,
            [
                backend.PlanStep(
                    step_id="99-copy_file",
                    kind="copy_file",
                    description="update the helper",
                    source=str(version_b),
                    target=str(target),
                    mode=0o755,
                )
            ],
        )

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertEqual(target.read_bytes(), b"USER EDIT AFTER INSTALL\n")

    def test_fresh_install_after_uninstall_restores_user_artifact_again(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "hyprctl"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"USER ORIGINAL\n")
        target.chmod(0o600)

        self.install(sandbox)
        version_b = Path(sandbox.base) / "hyprctl-v2"
        version_b.write_bytes(b"managed version B\n")
        backend.execute_plan(
            sandbox.env,
            [
                backend.PlanStep(
                    step_id="99-copy_file",
                    kind="copy_file",
                    description="update the helper",
                    source=str(version_b),
                    target=str(target),
                    mode=0o755,
                )
            ],
        )
        backend.uninstall(sandbox.env)
        self.assertEqual(target.read_bytes(), b"USER ORIGINAL\n")

        _, fresh = self.install(sandbox)
        self.assertGreaterEqual(fresh.executed, 1)
        self.assertNotEqual(target.read_bytes(), b"USER ORIGINAL\n")

        second = backend.uninstall(sandbox.env)
        self.assertTrue(second.backup_id)
        self.assertEqual(target.read_bytes(), b"USER ORIGINAL\n")
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)

    def test_uninstall_restores_prior_file_when_artifact_was_deleted(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "hyprctl"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"USER ORIGINAL\n")

        self.install(sandbox)
        self.assertNotEqual(target.read_bytes(), b"USER ORIGINAL\n")
        target.unlink()

        backend.uninstall(sandbox.env)
        self.assertTrue(target.is_file())
        self.assertEqual(target.read_bytes(), b"USER ORIGINAL\n")

    def test_uninstall_removes_only_tracked_artifacts(self):
        sandbox = self.make_sandbox()
        self.install(sandbox)
        unrelated_bin = Path(sandbox.env.bin_dir) / "my-own-tool"
        unrelated_bin.write_text("#!/bin/sh\n", encoding="utf-8")
        unrelated_config = Path(sandbox.env.config_home) / "quickshell" / "other-shell"
        unrelated_config.mkdir(parents=True)
        unrelated_config_file = unrelated_config / "shell.qml"
        unrelated_config_file.write_text("// mine\n", encoding="utf-8")

        result = backend.uninstall(sandbox.env)
        self.assertGreater(result.executed, 10)
        self.assertTrue(result.backup_id)

        for name in backend.BIN_SCRIPTS + ("end4-kwin-bridge", "end4-session"):
            self.assertFalse(os.path.lexists(Path(sandbox.env.bin_dir) / name), name)
        self.assertFalse(os.path.lexists(Path(sandbox.env.config_home) / "quickshell" / "end4-pC"))
        self.assertFalse((Path(sandbox.env.config_home) / "autostart" / "end4-pC.desktop").exists())
        self.assertFalse((Path(sandbox.env.data_home) / "wayland-sessions" / "end4-pC.desktop").exists())
        self.assertFalse((Path(sandbox.env.data_home) / "kwin" / "scripts" / "end4-pc-bridge" / "metadata.json").exists())
        self.assertTrue(unrelated_bin.exists())
        self.assertEqual(unrelated_config_file.read_text(), "// mine\n")

        # A second uninstall finds nothing left to do and writes no state.
        second = backend.uninstall(sandbox.env)
        self.assertEqual(second.backup_id, "")

        # Uninstall is itself reversible: the artifacts return.
        rollback = backend.rollback_backup(sandbox.env, result.backup_id)
        self.assertTrue(rollback.ok, rollback.errors)
        self.assertTrue((Path(sandbox.env.bin_dir) / "end4-session").is_file())
        self.assertTrue((Path(sandbox.env.config_home) / "quickshell" / "end4-pC").is_symlink())

    def test_uninstall_without_manifest_is_a_noop(self):
        sandbox = self.make_sandbox()
        self.install(sandbox)
        state = Path(sandbox.env.state_home)
        for child in sorted(state.rglob("*"), reverse=True):
            if child.is_file():
                child.unlink()
            elif child.is_dir():
                child.rmdir()
        state.rmdir()

        modified = Path(sandbox.env.bin_dir) / "hyprctl"
        modified.write_bytes(b"locally modified\n")
        result = backend.uninstall(sandbox.env)
        # No manifest means nothing is managed: the installer refuses to guess
        # targets and deletes nothing (no blind-deletion fallback).
        self.assertEqual(result.backup_id, "")
        self.assertEqual(result.executed, 0)
        self.assertTrue(modified.exists())
        self.assertEqual(modified.read_bytes(), b"locally modified\n")
        self.assertTrue((Path(sandbox.env.bin_dir) / "end4-session").exists())


class ConfinementTests(InstallerTestCase):
    def test_symlinked_ancestor_escape_is_rejected(self):
        sandbox = self.make_sandbox()
        outside = Path(sandbox.base) / "outside"
        outside.mkdir()
        config = Path(sandbox.env.config_home)
        config.mkdir(parents=True)
        (config / "systemd").symlink_to(outside)

        plan = backend.build_plan(sandbox.env, build_rust=False)
        with self.assertRaises(backend.ExecutionError) as caught:
            backend.execute_plan(sandbox.env, plan)
        self.assertIn("symlink", str(caught.exception.cause).lower())
        # Rollback cleans the steps applied before the escape was detected and
        # nothing is ever written through the escaping symlink.
        self.assertTrue(caught.exception.rollback.ok, caught.exception.rollback.errors)
        self.assertEqual(list(outside.iterdir()), [])
        self.assertFalse((outside / "user").exists())

    def test_manifest_symlink_is_rejected(self):
        sandbox = self.make_sandbox()
        _, result = self.install(sandbox)
        backup_id = result.backup_id
        manifest = Path(sandbox.env.backup_root) / backup_id / "manifest.json"
        outside = Path(sandbox.base) / "real-manifest.json"
        outside.write_text(manifest.read_text(), encoding="utf-8")
        manifest.unlink()
        manifest.symlink_to(outside)
        self.assertEqual(backend.load_manifest(sandbox.env, backup_id), {})
        with self.assertRaises(backend.InstallerError):
            backend.rollback_backup(sandbox.env, backup_id)


class ConflictTests(InstallerTestCase):
    def test_rollback_detects_user_edits_as_conflict(self):
        sandbox = self.make_sandbox()
        _, result = self.install(sandbox)
        session = Path(sandbox.env.bin_dir) / "end4-session"
        session.write_bytes(b"user edited helper\n")

        rollback = backend.rollback_backup(sandbox.env, result.backup_id)
        self.assertTrue(rollback.ok, rollback.errors)
        self.assertGreaterEqual(rollback.kept, 1)
        self.assertTrue(any("conflict" in detail for detail in rollback.details))
        self.assertTrue(session.exists())
        self.assertEqual(session.read_bytes(), b"user edited helper\n")

    def test_uninstall_skips_changed_artifact(self):
        sandbox = self.make_sandbox()
        self.install(sandbox)
        session = Path(sandbox.env.bin_dir) / "end4-session"
        session.write_bytes(b"user edited helper\n")

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertTrue(session.exists())
        self.assertEqual(session.read_bytes(), b"user edited helper\n")
        # Unchanged artifacts are still removed.
        self.assertFalse((Path(sandbox.env.bin_dir) / "end4-color-pick").exists())

    def test_uninstall_keeps_post_install_edit_instead_of_restoring_previous_file(self):
        sandbox = self.make_sandbox()
        target = Path(sandbox.env.bin_dir) / "hyprctl"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"USER ORIGINAL\n")
        target.chmod(0o600)

        self.install(sandbox)
        target.write_bytes(b"USER EDIT AFTER INSTALL\n")

        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertEqual(target.read_bytes(), b"USER EDIT AFTER INSTALL\n")
        self.assertTrue(any("kept: file content differs" in line for line in result.log))
        manifest = backend.load_manifest(sandbox.env, result.backup_id)
        entry = next(e for e in manifest["entries"] if e["target"] == str(target))
        self.assertTrue(entry["conflict"])
        self.assertEqual(entry["result_state"], "conflict")

    def test_partial_rollback_persists_progress_and_retries(self):
        sandbox = self.make_sandbox()
        bin_dir = Path(sandbox.env.bin_dir)
        bin_dir.mkdir(parents=True)
        previous = bin_dir / "end4-color-pick"
        previous.write_bytes(b"# original user helper\n")
        previous.chmod(0o700)

        _, result = self.install(sandbox)
        target = str(previous)
        real_write = backend._atomic_write

        def flaky(path, data, mode):
            if path == target:
                raise OSError("injected rollback failure")
            return real_write(path, data, mode)

        with mock.patch.object(backend, "_atomic_write", side_effect=flaky):
            first = backend.rollback_backup(sandbox.env, result.backup_id)
        self.assertFalse(first.ok)
        self.assertTrue(first.errors)

        manifest = backend.load_manifest(sandbox.env, result.backup_id)
        self.assertFalse(manifest["rolled_back"])
        self.assertTrue(manifest["rollback_incomplete"])
        self.assertGreater(len(manifest["rollback_progress"]), 1)

        second = backend.rollback_backup(sandbox.env, result.backup_id)
        self.assertTrue(second.ok, second.errors)
        self.assertEqual(previous.read_bytes(), b"# original user helper\n")
        self.assertEqual(stat.S_IMODE(previous.stat().st_mode), 0o700)
        manifest = backend.load_manifest(sandbox.env, result.backup_id)
        self.assertTrue(manifest["rolled_back"])


class IntegrityTests(InstallerTestCase):
    def test_unchanged_steps_are_not_rewritten(self):
        sandbox = self.make_sandbox()
        self.install(sandbox)
        plan = backend.build_plan(sandbox.env, build_rust=False)

        writes: list[str] = []
        real_write = backend._atomic_write

        def spy(path, data, mode):
            writes.append(path)
            return real_write(path, data, mode)

        with mock.patch.object(backend, "_atomic_write", side_effect=spy):
            result = backend.execute_plan(sandbox.env, plan)

        artifacts = [path for path in writes if not path.endswith("manifest.json")]
        self.assertEqual(artifacts, [], "unchanged steps must not be rewritten")
        self.assertEqual(result.executed, 0)
        non_run = sum(1 for step in plan if step.kind != "run")
        self.assertEqual(result.unchanged, non_run)

        # A mode-only drift is detected and repaired.
        session = Path(sandbox.env.bin_dir) / "end4-session"
        session.chmod(0o600)
        repaired = backend.execute_plan(sandbox.env, backend.build_plan(sandbox.env, build_rust=False))
        self.assertGreaterEqual(repaired.executed, 1)
        self.assertEqual(stat.S_IMODE(session.stat().st_mode), 0o755)

    def test_repair_preserves_original_backup_provenance(self):
        sandbox = self.make_sandbox()
        bin_dir = Path(sandbox.env.bin_dir)
        bin_dir.mkdir(parents=True)
        original = bin_dir / "hyprctl"
        original.write_bytes(b"USER ORIGINAL\n")
        original.chmod(0o600)

        _, first = self.install(sandbox)
        version_a = original.read_bytes()
        self.assertNotEqual(version_a, b"USER ORIGINAL\n")

        new_source = Path(sandbox.base) / "new-hyprctl"
        new_source.write_bytes(b"new managed helper\n")
        plan = [
            backend.PlanStep(
                step_id="99-copy_file",
                kind="copy_file",
                description="update the helper",
                source=str(new_source),
                target=str(original),
                mode=0o755,
            )
        ]
        updated = backend.execute_plan(sandbox.env, plan)
        manifest = backend.load_manifest(sandbox.env, updated.backup_id)
        entry = next(e for e in manifest["entries"] if e["target"] == str(original))
        self.assertEqual(entry["provenance"], first.backup_id)
        self.assertEqual(entry["origin"], "file")
        self.assertEqual(entry["original_mode"], 0o600)

        rollback = backend.rollback_backup(sandbox.env, updated.backup_id)
        self.assertTrue(rollback.ok, rollback.errors)
        self.assertEqual(original.read_bytes(), version_a)
        self.assertEqual(stat.S_IMODE(original.stat().st_mode), 0o755)
        backend.uninstall(sandbox.env)
        self.assertEqual(original.read_bytes(), b"USER ORIGINAL\n")
        self.assertEqual(stat.S_IMODE(original.stat().st_mode), 0o600)

    def test_uninstall_removes_file_whose_provenance_was_absent(self):
        sandbox = self.make_sandbox()
        self.install(sandbox)
        target = Path(sandbox.env.bin_dir) / "hyprctl"
        self.assertTrue(target.is_file())

        new_source = Path(sandbox.base) / "hyprctl-v2"
        new_source.write_bytes(b"managed v2\n")
        backend.execute_plan(
            sandbox.env,
            [
                backend.PlanStep(
                    step_id="99-copy_file",
                    kind="copy_file",
                    description="update the helper",
                    source=str(new_source),
                    target=str(target),
                    mode=0o755,
                )
            ],
        )
        # The update replaced an artifact this installer originally created, so
        # uninstall must remove it instead of trying to restore a backup.
        result = backend.uninstall(sandbox.env)
        self.assertTrue(result.backup_id)
        self.assertFalse(target.exists())


class ActivationTests(InstallerTestCase):
    def graphical_env(self, sandbox: Sandbox) -> backend.InstallEnv:
        return replace(
            sandbox.env,
            wayland_display="wayland-test",
            runtime_dir=str(sandbox.base / "runtime"),
            session_bus=f"unix:path={sandbox.base}/no-live-bus",
        )

    def test_graphical_plan_ends_with_activation_transaction(self):
        sandbox = self.make_sandbox()
        env = self.graphical_env(sandbox)
        plan = backend.build_plan(env, build_rust=False)
        stop, marker, start = plan[-3], plan[-2], plan[-1]
        self.assertEqual(stop.kind, "run")
        self.assertEqual(stop.argv[1:], ("--user", "stop", "plasma-plasmashell.service"))
        self.assertEqual(stop.undo_kind, backend.UNDO_PLASMA_STOP)
        self.assertEqual(stop.undo_subject, backend.PLASMASHELL_UNIT)
        self.assertEqual(marker.argv[1:], ("--user", "set-environment", "END4_SESSION=1"))
        self.assertEqual(marker.undo_kind, backend.UNDO_END4_SESSION_SET)
        self.assertEqual(marker.undo_subject, "END4_SESSION")
        self.assertEqual(start.argv, (os.path.join(env.bin_dir, "end4-session"), "--shell-only"))
        self.assertEqual(start.undo_kind, backend.UNDO_SHELL_START)
        self.assertEqual(start.undo_subject, backend.QUICKSHELL_CONFIG)
        # Nothing in the plan registers a separate login session.
        self.assertFalse(any("wayland-sessions" in step.target for step in plan))

    def test_launcher_probes_only_its_pid_and_reports_real_readiness(self):
        # No compositor or D-Bus. A temporary socket and recording executables
        # exercise the launcher without reaching the user's display or manager.
        sandbox = self.make_sandbox()
        env = self.graphical_env(sandbox)
        runtime = Path(env.runtime_dir)
        runtime.mkdir(mode=0o700)
        command_env = backend._command_environ(replace(env, path=f"{sandbox.bin}:/usr/bin"))
        command_env.update(END4_INSTALLER_ACTIVATION="1", END4_SPLASH_READY_TIMEOUT="0")
        _write_executable(sandbox.bin / "dbus-send")
        _write_executable(sandbox.bin / "busctl", "#!/bin/sh\nexit 1\n")
        _write_executable(sandbox.bin / "systemctl", """#!/bin/sh
printf '%s\\n' "$*" >> "$XDG_RUNTIME_DIR/systemctl.log"
""")
        # Model an environ read before the new child has exec'd with its
        # final environment. An existing wrong-display process is tested below.
        _write_executable(sandbox.bin / "grep", """#!/bin/sh
if [ "$1" = -Fzxq ] && [ ! -e "$XDG_RUNTIME_DIR/pre-exec-probe" ]; then
    : > "$XDG_RUNTIME_DIR/pre-exec-probe"
    exit 1
fi
exec /usr/bin/grep "$@"
""")
        _write_executable(sandbox.bin / "qs", """#!/bin/sh
r=$XDG_RUNTIME_DIR
if [ "$1" = ipc ]; then
    printf '%s\\n' "$*" >> "$r/ipc.log"
    [ ! -e "$r/crash" ] || exit 1
    [ "$2" = --pid ] && [ "$3" = "$(cat "$r/fake-pid")" ] || exit 1
    case "$(wc -l < "$r/ipc.log")" in
        1) echo true; exit 1 ;;
        2) echo false; exit 0 ;;
        *) echo true; exit 0 ;;
    esac
fi
printf '%s\\n' "$$" > "$r/fake-pid"
[ ! -e "$r/crash" ] || exit 7
for i in $(seq 1 30); do [ ! -e "$r/stop" ] || exit 0; sleep 0.1; done
""")
        launcher = ["/usr/bin/bash", str(ROOT / "kde/bin/end4-session"), "--shell-only"]
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(str(runtime / env.wayland_display))
            listener.listen()
            try:
                result = subprocess.run(launcher, env=command_env, capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stderr)
                pid = (runtime / "fake-pid").read_text().strip()
                self.assertEqual(result.stdout.strip(), f"end4-ready started {pid}")
                calls = (runtime / "ipc.log").read_text().splitlines()
                self.assertEqual(calls, [f"ipc --pid {pid} call startup isReady"] * 3)
                reused = subprocess.run(launcher, env=command_env, capture_output=True, text=True, timeout=5)
                self.assertEqual(reused.stdout.strip(), f"end4-ready existing {pid}")
                self.assertEqual(reused.returncode, 0, reused.stderr)
                wrong_display = subprocess.run(
                    launcher, env=dict(command_env, WAYLAND_DISPLAY="other-display"),
                    capture_output=True, text=True, timeout=1,
                )
                self.assertNotEqual(wrong_display.returncode, 0)
                self.assertNotIn("end4-ready", wrong_display.stdout)
                self.assertEqual((runtime / "ipc.log").read_text().splitlines(), calls + [calls[0]])
                self.assertNotIn("stop", (runtime / "systemctl.log").read_text())
            finally:
                (runtime / "stop").touch()

            # A launcher returning from backgrounding is not a successful handoff.
            # Wait until our bounded fake has actually exited before the crash case.
            for _ in range(30):
                if not Path(f"/proc/{pid}/cmdline").exists() or not Path(f"/proc/{pid}/cmdline").read_bytes():
                    break
                time.sleep(0.02)
            (runtime / "crash").touch()
            crashed = subprocess.run(launcher, env=command_env, capture_output=True, text=True, timeout=5)
            self.assertNotEqual(crashed.returncode, 0)
            self.assertNotIn("end4-ready", crashed.stdout)

    def test_launch_without_ready_receipt_recovers_marker_and_active_plasma(self):
        sandbox = self.make_sandbox()
        env = self.graphical_env(sandbox)
        plan = backend._activation_steps(env, backend._step_factory())
        for reply in ("", "true\n", "old instance ready\n"):
            calls = []
            def recorded(argv, **kwargs):
                argv = list(argv)
                calls.append(argv)
                text = ""
                if "is-active" in argv:
                    text = "active\n"
                elif "--shell-only" in argv:
                    self.assertEqual(kwargs["env"]["END4_INSTALLER_ACTIVATION"], "1")
                    text = reply
                return subprocess.CompletedProcess(argv, 0, text, "")

            with self.subTest(reply=reply), mock.patch.object(subprocess, "run", side_effect=recorded):
                with self.assertRaises(backend.ExecutionError) as raised:
                    backend.execute_plan(env, plan, run_commands=True)
                self.assertTrue(raised.exception.rollback.ok)
                self.assertEqual(calls[-3][1:], ["--user", "unset-environment", "END4_SESSION"])
                self.assertEqual(calls[-2][1:], ["--user", "start", backend.PLASMASHELL_UNIT])
                self.assertEqual(calls[-1][1:], ["--user", "is-active", backend.PLASMASHELL_UNIT])

    def test_shell_undo_requires_same_instance_and_ownership(self):
        sandbox = self.make_sandbox()
        env = self.graphical_env(sandbox)
        start = backend._activation_steps(env, backend._step_factory())[-1]
        for owner in ("started", "existing"):
            with self.subTest(owner=owner):
                entry = {}
                receipt = subprocess.CompletedProcess([], 0, f"end4-ready {owner} 123\n", "")
                with mock.patch.object(subprocess, "run", return_value=receipt), \
                        mock.patch.object(backend, "_live_shell_identity", return_value="boot:1"):
                    backend._apply_step(env, start, entry, True)
                    record = dict(entry["prior"], kind=start.undo_kind, subject=start.undo_subject)
                    expected = (env.which("qs"), "kill", "--pid", "123") if owner == "started" else ()
                    self.assertEqual(backend._undo_argv(env, record), expected)
                with mock.patch.object(backend, "_live_shell_identity", return_value="boot:2"):
                    self.assertEqual(backend._undo_argv(env, record), ())

    def test_undo_restores_only_runtime_that_changed(self):
        sandbox = self.make_sandbox()
        env = self.graphical_env(sandbox)
        systemctl = env.which("systemctl")
        qs = env.which("qs")

        def undo(kind: str, **prior) -> tuple[str, ...]:
            return backend._undo_argv(
                env, {"kind": kind, "subject": "", **prior}
            )

        self.assertEqual(
            undo(backend.UNDO_PLASMA_STOP, subject=backend.PLASMASHELL_UNIT, prior_active=True),
            (systemctl, "--user", "start", backend.PLASMASHELL_UNIT),
        )
        self.assertEqual(
            undo(backend.UNDO_PLASMA_STOP, subject=backend.PLASMASHELL_UNIT, prior_active=False),
            (),
        )
        self.assertEqual(
            undo(backend.UNDO_PLASMA_STOP, subject=backend.PLASMASHELL_UNIT, prior_active=None),
            (),
        )
        self.assertEqual(
            undo(backend.UNDO_PLASMA_START, subject=backend.PLASMASHELL_UNIT, prior_active=False),
            (systemctl, "--user", "stop", backend.PLASMASHELL_UNIT),
        )
        self.assertEqual(
            undo(backend.UNDO_PLASMA_START, subject=backend.PLASMASHELL_UNIT, prior_active=True),
            (),
        )
        self.assertEqual(
            undo(backend.UNDO_SHELL_START, subject=backend.QUICKSHELL_CONFIG, prior_running=False),
            (qs, "kill", "-c", backend.QUICKSHELL_CONFIG),
        )
        self.assertEqual(
            undo(backend.UNDO_SHELL_START, subject=backend.QUICKSHELL_CONFIG, prior_running=True),
            (),
        )
        self.assertEqual(
            undo(backend.UNDO_SHELL_START, subject=backend.QUICKSHELL_CONFIG, prior_running=None),
            (),
        )
        self.assertEqual(
            undo(backend.UNDO_SHELL_STOP, subject=backend.QUICKSHELL_CONFIG, prior_running=True),
            (os.path.join(env.bin_dir, "end4-session"), "--shell-only"),
        )
        self.assertEqual(
            undo(backend.UNDO_SHELL_STOP, subject=backend.QUICKSHELL_CONFIG, prior_running=False),
            (),
        )
        self.assertEqual(
            undo(backend.UNDO_END4_SESSION_SET, subject="END4_SESSION", prior_set=False),
            (systemctl, "--user", "unset-environment", "END4_SESSION"),
        )
        self.assertEqual(
            undo(backend.UNDO_END4_SESSION_SET, subject="END4_SESSION", prior_set=True),
            (),
        )
        self.assertEqual(
            undo(backend.UNDO_END4_SESSION_SET, subject="END4_SESSION", prior_set=None),
            (),
        )
        # An unknown subject never produces an argv.
        self.assertEqual(undo(backend.UNDO_PLASMA_STOP, subject="evil.service", prior_active=True), ())
        self.assertEqual(undo(backend.UNDO_SHELL_START, subject="evil", prior_running=False), ())


class DeactivationTests(InstallerTestCase):
    def recorder(self, sandbox: Sandbox, *names: str) -> Path:
        log = sandbox.base / "commands.log"
        body = "#!/bin/sh\nprintf '%s %s\\n' \"$0\" \"$*\" >> \"$END4_TEST_COMMAND_LOG\"\nexit 0\n"
        for name in names:
            _write_executable(sandbox.bin / name, body)
        return log

    def test_uninstall_deactivates_runtime_before_restoring_plasma(self):
        sandbox = self.make_sandbox()
        log = self.recorder(sandbox, "systemctl", "kwriteconfig6", "kreadconfig6", "qdbus6", "qs")
        self.install(sandbox)

        plan = backend.plan_uninstall(sandbox.env)
        kinds = [step.kind for step in plan]
        self.assertEqual(kinds[0], "run")
        self.assertEqual(plan[-1].kind, "run")
        self.assertEqual(plan[-1].argv[1:], ("--user", "start", "plasma-plasmashell.service"))
        self.assertEqual(plan[-1].undo_kind, backend.UNDO_PLASMA_START)

        with mock.patch.dict(os.environ, {"END4_TEST_COMMAND_LOG": str(log)}):
            result = backend.uninstall(sandbox.env, run_commands=True)
        self.assertTrue(result.ok)
        self.assertTrue(result.backup_id)

        calls = log.read_text(encoding="utf-8").splitlines()
        joined = "\n".join(calls)
        self.assertIn("systemctl --user disable --now end4-kwin-bridge.service", joined)
        self.assertIn(
            "kwriteconfig6 --file kwinrc --group Plugins --key end4-pc-bridgeEnabled false",
            joined,
        )
        self.assertIn("qs kill --any-display -c end4-pC", joined)
        self.assertIn("systemctl --user unset-environment END4_SESSION", joined)
        self.assertIn("systemctl --user start plasma-plasmashell.service", joined)
        # Plasma returns only after the shell is gone.
        self.assertLess(
            next(i for i, line in enumerate(calls) if "qs kill --any-display" in line),
            next(i for i, line in enumerate(calls) if "start plasma-plasmashell.service" in line),
        )
        for line in calls:
            self.assertEqual(Path(line.split(" ", 1)[0]).parent, sandbox.bin, line)

    def _install_with_recorders(self, sandbox):
        log = self.recorder(sandbox, "systemctl", "kwriteconfig6", "kreadconfig6", "qdbus6", "qs")
        plan = backend.build_plan(sandbox.env, build_rust=False)
        with mock.patch.dict(os.environ, {"END4_TEST_COMMAND_LOG": str(log)}):
            backend.execute_plan(sandbox.env, plan, run_commands=True)
        return log

    def _kwin_uninstall_argv(self, sandbox):
        plan = backend.plan_uninstall(sandbox.env)
        steps = [s for s in plan if s.undo_kind == backend.UNDO_KWIN_PLUGIN]
        self.assertEqual(len(steps), 1, [s.description for s in plan])
        return steps[0].argv

    def test_uninstall_restores_prior_kwin_plugin_value(self):
        # Prior "false" before the first install must come back, even though
        # a repeat install later captures the "true" the first install wrote:
        # the oldest recorded prior is the provenance.
        sandbox = self.make_sandbox()
        kwinrc = Path(sandbox.env.config_home) / "kwinrc"
        kwinrc.parent.mkdir(parents=True, exist_ok=True)
        kwinrc.write_text("[Plugins]\nend4-pc-bridgeEnabled=false\n", encoding="utf-8")
        self._install_with_recorders(sandbox)
        kwinrc.write_text("[Plugins]\nend4-pc-bridgeEnabled=true\n", encoding="utf-8")
        self._install_with_recorders(sandbox)
        argv = self._kwin_uninstall_argv(sandbox)
        self.assertEqual(argv[-1], "false", argv)

    def test_uninstall_deletes_absent_kwin_plugin_key(self):
        sandbox = self.make_sandbox()
        self._install_with_recorders(sandbox)
        self.assertEqual(self._kwin_uninstall_argv(sandbox)[-1], "--delete")

        # A present-but-empty prior value is restored as empty, not deleted.
        sandbox = self.make_sandbox()
        kwinrc = Path(sandbox.env.config_home) / "kwinrc"
        kwinrc.parent.mkdir(parents=True, exist_ok=True)
        kwinrc.write_text("[Plugins]\nend4-pc-bridgeEnabled=\n", encoding="utf-8")
        self._install_with_recorders(sandbox)
        self.assertEqual(self._kwin_uninstall_argv(sandbox)[-1], "")

    def test_uninstall_kwin_prior_starts_new_segment_after_uninstall(self):
        # Install (prior absent) -> uninstall deletes the key -> user plants
        # "false" -> install captures "false". The next uninstall must
        # restore "false" (the prior of the current segment), not delete.
        sandbox = self.make_sandbox()
        self._install_with_recorders(sandbox)
        backend.uninstall(sandbox.env)
        kwinrc = Path(sandbox.env.config_home) / "kwinrc"
        kwinrc.parent.mkdir(parents=True, exist_ok=True)
        kwinrc.write_text("[Plugins]\nend4-pc-bridgeEnabled=false\n", encoding="utf-8")
        self._install_with_recorders(sandbox)
        self.assertEqual(self._kwin_uninstall_argv(sandbox)[-1], "false")

    def test_uninstall_removes_only_empty_installer_created_dirs(self):
        sandbox = self.make_sandbox()
        self.install(sandbox)
        kwin_dir = Path(sandbox.env.data_home) / "kwin" / "scripts" / backend.KWIN_SCRIPT_NAME
        dropin_dir = Path(sandbox.env.config_home) / "systemd" / "user" / backend.AUTOSTART_DROPIN_DIR
        quickshell_dir = Path(sandbox.env.config_home) / "quickshell"
        for directory in (kwin_dir, dropin_dir, quickshell_dir):
            self.assertTrue(directory.is_dir(), directory)
        keep = Path(sandbox.env.config_home) / "autostart" / "keep.txt"
        keep.write_text("mine\n", encoding="utf-8")

        backend.uninstall(sandbox.env)

        self.assertFalse(kwin_dir.exists())
        self.assertFalse(dropin_dir.exists())
        self.assertFalse(quickshell_dir.exists())
        # A directory populated by the user after install is kept intact.
        self.assertTrue(keep.is_file())
        self.assertTrue((Path(sandbox.env.config_home) / "autostart").is_dir())


class LegacyArtifactTests(InstallerTestCase):
    def test_legacy_artifacts_are_reported_and_never_deleted(self):
        sandbox = self.make_sandbox()
        env = sandbox.env
        session = Path(env.data_home) / "wayland-sessions" / "end4-pC.desktop"
        session.parent.mkdir(parents=True)
        session.write_text("legacy dedicated session\n", encoding="utf-8")
        dropin = Path(env.config_home) / "systemd" / "user" / "plasma-plasmashell.service.d" / "end4-session.conf"
        dropin.parent.mkdir(parents=True)
        dropin.write_text("legacy plasmashell drop-in\n", encoding="utf-8")
        autostart = Path(env.config_home) / "autostart" / "end4-pC.desktop"
        autostart.parent.mkdir(parents=True)
        autostart.write_bytes(backend._desktop_autostart(env).encode())

        issues = "\n".join(backend.preflight(env).issues)
        self.assertIn("legacy autostart entry left untouched", issues)
        self.assertIn("legacy dedicated login session entry left untouched", issues)
        self.assertIn("legacy plasmashell suppression drop-in left untouched", issues)

        self.install(sandbox)
        result = backend.uninstall(env)
        self.assertTrue(result.backup_id)

        self.assertEqual(session.read_text(encoding="utf-8"), "legacy dedicated session\n")
        self.assertEqual(dropin.read_text(encoding="utf-8"), "legacy plasmashell drop-in\n")
        self.assertEqual(autostart.read_bytes(), backend._desktop_autostart(env).encode())


class RustRollbackTests(InstallerTestCase):
    def test_failing_cargo_build_rolls_back_instead_of_falling_back(self):
        sandbox = self.make_sandbox(with_cargo=True)
        _write_executable(
            sandbox.bin / "cargo",
            "#!/bin/sh\necho 'error: broken toolchain' >&2\nexit 101\n",
        )
        plan = backend.build_plan(sandbox.env, build_from_source=True)
        with self.assertRaises(backend.ExecutionError) as caught:
            backend.execute_plan(sandbox.env, plan, run_commands=True)
        error = caught.exception
        self.assertEqual(error.step.tool, "cargo")
        self.assertIn("exited 101", str(error.cause))
        self.assertTrue(error.rollback.ok, error.rollback.errors)
        # The Python daemon was not silently substituted and no half-installed
        # artifact survived the strict rollback.
        self.assertFalse(os.path.lexists(Path(sandbox.env.bin_dir) / "end4-kwin-bridge"))
        self.assertFalse((Path(sandbox.env.data_home) / "kwin").exists())
        self.assertFalse((Path(sandbox.env.config_home) / "autostart" / "end4-pC.desktop").exists())


class CommandSandboxTests(InstallerTestCase):
    def test_external_commands_resolve_through_env_path(self):
        sandbox = self.make_sandbox()
        log = sandbox.base / "commands.log"
        recorder = (
            "#!/bin/sh\n"
            'printf \'%s %s\\n\' "$0" "$*" >> "$END4_TEST_COMMAND_LOG"\n'
            "exit 0\n"
        )
        for name in ("systemctl", "kwriteconfig6", "kreadconfig6", "qdbus6"):
            _write_executable(sandbox.bin / name, recorder)

        plan = backend.build_plan(sandbox.env, build_rust=False)
        # A dead bus plus a recording qdbus6 proves no live session is reached.
        with mock.patch.dict(
            os.environ,
            {
                "END4_TEST_COMMAND_LOG": str(log),
                "DBUS_SESSION_BUS_ADDRESS": f"unix:path={sandbox.base}/no-live-bus",
            },
        ):
            result = backend.execute_plan(sandbox.env, plan, run_commands=True)
            rollback = backend.rollback_backup(sandbox.env, result.backup_id, run_commands=True)
        self.assertTrue(rollback.ok, rollback.errors)

        lines = log.read_text(encoding="utf-8").splitlines()
        self.assertTrue(lines, "no external command reached the sandbox stubs")
        for line in lines:
            tool = line.split(" ", 1)[0]
            self.assertEqual(Path(tool).parent, sandbox.bin, line)
        joined = "\n".join(lines)
        self.assertIn("systemctl --user daemon-reload", joined)
        self.assertIn("systemctl --user enable --now end4-kwin-bridge.service", joined)
        self.assertIn("qdbus6 org.kde.KWin /KWin reconfigure", joined)
        self.assertIn("systemctl --user disable --now end4-kwin-bridge.service", joined)
        self.assertIn("kwriteconfig6 --file kwinrc --group Plugins --key end4-pc-bridgeEnabled --delete", joined)


_DM_SYSTEMCTL_STUB = """#!/bin/sh
printf '%s %s\\n' "$0" "$*" >> "$END4_TEST_COMMAND_LOG"
state="$END4_TEST_DM_STATE"
case "$*" in
  *"is-enabled plasmalogin.service"*) if [ -f "$state/plasmalogin.enabled" ]; then echo enabled; exit 0; fi; echo disabled; exit 1;;
  *"is-enabled sddm.service"*) if [ -f "$state/sddm.enabled" ]; then echo enabled; exit 0; fi; echo disabled; exit 1;;
  *"is-enabled "*) echo disabled; exit 1;;
  *"is-active plasmalogin.service"*) if [ -f "$state/plasmalogin.active" ]; then echo active; exit 0; fi; echo inactive; exit 3;;
  *"is-active sddm.service"*) if [ -f "$state/sddm.active" ]; then echo active; exit 0; fi; echo inactive; exit 3;;
  *"enable --now sddm.service"*) if [ -f "$state/fail-sddm-enable" ]; then echo "simulated sddm enable failure" >&2; exit 1; fi; touch "$state/sddm.enabled" "$state/sddm.active"; exit 0;;
  *"enable --now plasmalogin.service"*) touch "$state/plasmalogin.enabled" "$state/plasmalogin.active"; exit 0;;
  *"disable --now sddm.service"*) rm -f "$state/sddm.enabled" "$state/sddm.active"; exit 0;;
  *"disable --now "*) exit 0;;
  *"disable sddm.service"*) rm -f "$state/sddm.enabled"; exit 0;;
  *"enable sddm.service"*) touch "$state/sddm.enabled"; exit 0;;
  *"disable plasmalogin.service"*) rm -f "$state/plasmalogin.enabled"; exit 0;;
  *"enable plasmalogin.service"*) touch "$state/plasmalogin.enabled"; exit 0;;
  *) exit 0;;
esac
"""

_DM_RECORDER = "#!/bin/sh\nprintf '%s %s\\n' \"$0\" \"$*\" >> \"$END4_TEST_COMMAND_LOG\"\nexit 0\n"


class SddmLoginTests(InstallerTestCase):
    """Opt-in Plasma Login Manager -> SDDM swap, sandbox-only.

    Every system path (theme dir, drop-in dir, display-manager link) is
    redirected into the test tmpdir and pacman/pkexec/systemctl are stub
    scripts on the sandbox PATH: nothing here can invoke pkexec for real,
    stop/start a host service, switch the host display manager or write
    the host /etc or /usr.
    """

    def make_sddm_env(self, sandbox, *, dm="plasmalogin", theme=True, sddm_found=True, dropin=None):
        log = sandbox.base / "commands.log"
        state = sandbox.base / "dm-state"
        state.mkdir(parents=True, exist_ok=True)
        _write_executable(sandbox.bin / "systemctl", _DM_SYSTEMCTL_STUB)
        _write_executable(sandbox.bin / "pkexec", _DM_RECORDER)
        if sddm_found:
            _write_executable(sandbox.bin / "sddm")
        elif (sandbox.bin / "sddm").exists():
            (sandbox.bin / "sddm").unlink()
        link_dir = sandbox.base / "etc" / "systemd" / "system"
        link_dir.mkdir(parents=True, exist_ok=True)
        link = link_dir / "display-manager.service"
        units = {"plasmalogin": "plasmalogin.service", "sddm": "sddm.service", "other": "gdm.service"}
        if dm in units:
            link.symlink_to(f"/usr/lib/systemd/system/{units[dm]}")
        if dm in ("plasmalogin", "sddm"):
            (state / f"{dm}.enabled").touch()
            (state / f"{dm}.active").touch()
        theme_source = sandbox.base / "theme-src"
        if theme:
            (theme_source / "assets").mkdir(parents=True, exist_ok=True)
            (theme_source / "metadata.desktop").write_text(
                "[Desktop Entry]\nName=end4-plasma\nComment=test theme\n", encoding="utf-8"
            )
            (theme_source / "main.qml").write_text("// test theme\n", encoding="utf-8")
            (theme_source / "assets" / "note.txt").write_text("asset\n", encoding="utf-8")
        themes_dir = sandbox.base / "usr" / "share" / "sddm" / "themes"
        conf_dir = sandbox.base / "etc" / "sddm.conf.d"
        if dropin is not None:
            conf_dir.mkdir(parents=True, exist_ok=True)
            (conf_dir / "90-end4-plasma.conf").write_text(dropin, encoding="utf-8")
        env = replace(
            sandbox.env,
            sddm_themes_dir=str(themes_dir),
            sddm_conf_dir=str(conf_dir),
            display_manager_link=str(link),
            sddm_theme_source=str(theme_source),
        )
        return env, log, state, theme_source, themes_dir, conf_dir, link

    def _patched(self, sandbox, log, state):
        return mock.patch.dict(
            os.environ,
            {"END4_TEST_COMMAND_LOG": str(log), "END4_TEST_DM_STATE": str(state)},
        )

    def _calls(self, log) -> list[str]:
        return log.read_text(encoding="utf-8").splitlines() if log.exists() else []

    def _index(self, calls, needle) -> int:
        return next(i for i, line in enumerate(calls) if needle in line)

    def _swap_install(self, env, sandbox, log, state):
        plan = backend.build_plan(env, build_rust=False, sddm_login=True)
        with self._patched(sandbox, log, state):
            result = backend.execute_plan(env, plan, run_commands=True)
        return plan, result

    def test_sddm_swap_succeeds_and_records_manifest(self):
        sandbox = self.make_sandbox()
        env, log, state, _src, themes_dir, conf_dir, _link = self.make_sddm_env(sandbox)
        plan, result = self._swap_install(env, sandbox, log, state)

        theme_root = themes_dir / "end4-plasma"
        self.assertEqual((theme_root / "metadata.desktop").read_text(encoding="utf-8").splitlines()[1], "Name=end4-plasma")
        self.assertTrue((theme_root / "main.qml").is_file())
        self.assertTrue((theme_root / "assets" / "note.txt").is_file())
        self.assertEqual(
            (conf_dir / "90-end4-plasma.conf").read_text(encoding="utf-8"),
            "[Theme]\nCurrent=end4-plasma\n",
        )
        # The seat owner is swapped only by the final two steps, in order.
        self.assertEqual(plan[-2].argv[1:], ("disable", "plasmalogin.service"))
        self.assertEqual(plan[-2].undo_kind, backend.UNDO_DISPLAY_MANAGER_UNIT)
        self.assertEqual(plan[-2].undo_subject, "plasmalogin.service")
        self.assertEqual(plan[-1].argv[1:], ("enable", "--now", "sddm.service"))
        self.assertEqual(plan[-1].undo_subject, "sddm.service")
        calls = self._calls(log)
        self.assertLess(
            self._index(calls, "disable plasmalogin.service"),
            self._index(calls, "enable --now sddm.service"),
        )
        self.assertFalse(any("pacman" in line for line in calls), "sddm stub present: no package step")

        manifest = backend.load_manifest(env, result.backup_id)
        self.assertTrue(manifest["completed"])
        self.assertEqual(manifest["mode"], "install")
        dm = {
            c["subject"]: c
            for c in manifest["commands"]
            if c.get("kind") == backend.UNDO_DISPLAY_MANAGER_UNIT
        }
        self.assertEqual(set(dm), {"plasmalogin.service", "sddm.service"})
        self.assertEqual(dm["plasmalogin.service"]["prior_dm"], "plasmalogin")
        self.assertTrue(dm["plasmalogin.service"]["prior_enabled"])
        self.assertTrue(dm["plasmalogin.service"]["prior_active"])
        self.assertFalse(dm["sddm.service"]["prior_enabled"])
        targets = {e["target"]: e["action"] for e in backend._manifest_entries(manifest)}
        self.assertEqual(targets[str(theme_root / "main.qml")], "created")
        self.assertEqual(targets[str(conf_dir / "90-end4-plasma.conf")], "created")

    def test_sddm_swap_aborts_before_display_manager_on_file_failure(self):
        sandbox = self.make_sandbox()
        env, log, state, _src, themes_dir, conf_dir, _link = self.make_sddm_env(sandbox)
        plan = backend.build_plan(env, build_rust=False, sddm_login=True)
        # Sabotage after planning: the theme root is a regular file, so the
        # mkdir step fails before any display-manager systemctl call.
        themes_dir.mkdir(parents=True, exist_ok=True)
        (themes_dir / "end4-plasma").write_text("blocker\n", encoding="utf-8")

        with self._patched(sandbox, log, state):
            with self.assertRaises(backend.ExecutionError) as caught:
                backend.execute_plan(env, plan, run_commands=True)
        self.assertTrue(caught.exception.rollback.ok, caught.exception.rollback.errors)
        calls = "\n".join(self._calls(log))
        self.assertNotIn("disable plasmalogin.service", calls)
        self.assertNotIn("enable --now sddm.service", calls)
        self.assertFalse((conf_dir / "90-end4-plasma.conf").exists())
        self.assertFalse((Path(env.bin_dir) / "end4-session").exists(), "user files rolled back too")
        self.assertTrue((state / "plasmalogin.enabled").exists())

    def test_sddm_enable_failure_rolls_back_halfway_swap(self):
        sandbox = self.make_sandbox()
        env, log, state, _src, themes_dir, conf_dir, _link = self.make_sddm_env(sandbox)
        (state / "fail-sddm-enable").touch()
        plan = backend.build_plan(env, build_rust=False, sddm_login=True)

        with self._patched(sandbox, log, state):
            with self.assertRaises(backend.ExecutionError) as caught:
                backend.execute_plan(env, plan, run_commands=True)
        self.assertTrue(caught.exception.rollback.ok, caught.exception.rollback.errors)
        calls = self._calls(log)
        # plasmalogin was disabled, sddm failed to start, rollback re-enabled
        # plasmalogin (undo of the disable step, with --now: it was active).
        self.assertLess(
            self._index(calls, "disable plasmalogin.service"),
            self._index(calls, "enable --now plasmalogin.service"),
        )
        self.assertTrue((state / "plasmalogin.enabled").exists())
        self.assertFalse((state / "sddm.enabled").exists())
        self.assertFalse((themes_dir / "end4-plasma" / "main.qml").exists())
        self.assertFalse((conf_dir / "90-end4-plasma.conf").exists())

    def test_sddm_reinstall_is_idempotent(self):
        sandbox = self.make_sandbox()
        env, log, state, _src, themes_dir, conf_dir, link = self.make_sddm_env(sandbox)
        _plan, _result = self._swap_install(env, sandbox, log, state)
        dropin_before = (conf_dir / "90-end4-plasma.conf").read_bytes()
        main_before = (themes_dir / "end4-plasma" / "main.qml").read_bytes()
        # systemctl enable in the stub world: the link now points at sddm.
        link.unlink()
        link.symlink_to("/usr/lib/systemd/system/sddm.service")

        plan2 = backend.build_plan(env, build_rust=False, sddm_login=True)
        self.assertFalse(any("disable" in step.argv and "plasmalogin.service" in step.argv for step in plan2))
        self.assertEqual(plan2[-1].argv[1:], ("enable", "--now", "sddm.service"))
        with self._patched(sandbox, log, state):
            result2 = backend.execute_plan(env, plan2, run_commands=True)
        self.assertEqual((conf_dir / "90-end4-plasma.conf").read_bytes(), dropin_before)
        self.assertEqual((themes_dir / "end4-plasma" / "main.qml").read_bytes(), main_before)
        manifest2 = backend.load_manifest(env, result2.backup_id)
        actions = {e["target"]: e["action"] for e in backend._manifest_entries(manifest2)}
        self.assertEqual(actions[str(conf_dir / "90-end4-plasma.conf")], "unchanged")
        self.assertEqual(actions[str(themes_dir / "end4-plasma" / "main.qml")], "unchanged")

    def test_sddm_uninstall_restores_plasmalogin_and_removes_theme_and_dropin(self):
        sandbox = self.make_sandbox()
        preseed = "[General]\nNumlock=on\n\n[Theme]\nCurrent=breeze\nFoo=bar\n"
        env, log, state, _src, themes_dir, conf_dir, _link = self.make_sddm_env(sandbox, dropin=preseed)
        (conf_dir / "10-user.conf").write_text("[General]\nNumlock=off\n", encoding="utf-8")
        self._swap_install(env, sandbox, log, state)

        installed_dropin = (conf_dir / "90-end4-plasma.conf").read_text(encoding="utf-8")
        self.assertEqual(installed_dropin.count("Current="), 1)
        self.assertIn("Current=end4-plasma", installed_dropin)
        self.assertIn("Numlock=on", installed_dropin, "unrelated keys preserved")
        self.assertIn("Foo=bar", installed_dropin, "unrelated Theme keys preserved")

        plan = backend.plan_uninstall(env)
        self.assertEqual(plan[0].argv[1:], ("disable", "--now", "sddm.service"))
        self.assertEqual(plan[1].argv[1:], ("enable", "plasmalogin.service"))
        self.assertEqual(plan[0].undo_kind, backend.UNDO_DISPLAY_MANAGER_UNIT)

        log.unlink(missing_ok=True)
        with self._patched(sandbox, log, state):
            result = backend.uninstall(env, run_commands=True)
        self.assertTrue(result.ok)
        calls = self._calls(log)
        self.assertLess(
            self._index(calls, "disable --now sddm.service"),
            self._index(calls, "enable plasmalogin.service"),
        )
        self.assertTrue((state / "plasmalogin.enabled").exists())
        self.assertFalse((state / "sddm.enabled").exists())
        self.assertFalse((themes_dir / "end4-plasma").exists(), "theme removed")
        self.assertEqual(
            (conf_dir / "90-end4-plasma.conf").read_text(encoding="utf-8"),
            preseed,
            "pre-existing drop-in restored byte-for-byte",
        )
        self.assertEqual((conf_dir / "10-user.conf").read_text(encoding="utf-8"), "[General]\nNumlock=off\n")

    def test_sddm_rollback_restores_plasmalogin_and_removes_theme_and_dropin(self):
        sandbox = self.make_sandbox()
        env, log, state, _src, themes_dir, conf_dir, _link = self.make_sddm_env(sandbox)
        _plan, result = self._swap_install(env, sandbox, log, state)

        log.unlink(missing_ok=True)
        with self._patched(sandbox, log, state):
            rollback = backend.rollback_backup(env, result.backup_id, run_commands=True)
        self.assertTrue(rollback.ok, rollback.errors)
        calls = self._calls(log)
        # Commands revert in reverse order: sddm off first, plasmalogin back.
        self.assertLess(
            self._index(calls, "disable --now sddm.service"),
            self._index(calls, "enable --now plasmalogin.service"),
        )
        self.assertTrue((state / "plasmalogin.enabled").exists())
        self.assertFalse((state / "sddm.enabled").exists())
        self.assertFalse((themes_dir / "end4-plasma" / "main.qml").exists())
        self.assertFalse((conf_dir / "90-end4-plasma.conf").exists())

    def test_sddm_refuses_non_arch(self):
        sandbox = self.make_sandbox()
        env, _log, _state, *_rest = self.make_sddm_env(sandbox)
        fake = sandbox.base / "os-release-debian"
        fake.write_text('NAME="Debian"\nID=debian\n', encoding="utf-8")
        env = replace(env, os_release_path=str(fake))
        with self.assertRaisesRegex(backend.InstallerError, "Arch"):
            backend.build_plan(env, build_rust=False, sddm_login=True)
        self.assertFalse(Path(env.bin_dir).exists())

    def test_sddm_refuses_missing_theme(self):
        for label, make_theme in (("absent", False), ("metadata-only", True)):
            with self.subTest(theme=label):
                sandbox = self.make_sandbox()
                env, _log, _state, theme_source, *_rest = self.make_sddm_env(sandbox, theme=make_theme)
                if label == "metadata-only":
                    (theme_source / "main.qml").unlink()
                self.assertFalse(backend.sddm_theme_exists(env))
                with self.assertRaisesRegex(backend.InstallerError, "missing.*fail closed|missing"):
                    backend.build_plan(env, build_rust=False, sddm_login=True)

    def test_sddm_refuses_when_sddm_unavailable(self):
        sandbox = self.make_sandbox()
        env, _log, _state, *_rest = self.make_sddm_env(sandbox, sddm_found=False)
        (sandbox.bin / "pacman").unlink()
        (sandbox.bin / "pkexec").unlink()
        with self.assertRaisesRegex(backend.InstallerError, "sddm is unavailable"):
            backend.build_plan(env, build_rust=False, sddm_login=True)

    def test_sddm_refuses_other_display_manager(self):
        sandbox = self.make_sandbox()
        env, _log, _state, *_rest = self.make_sddm_env(sandbox, dm="other")
        report = backend.preflight(env)
        self.assertEqual(report.display_manager, "other")
        self.assertFalse(report.sddm_swap_possible)
        with self.assertRaisesRegex(backend.InstallerError, "another display manager owns the seat"):
            backend.build_plan(env, build_rust=False, sddm_login=True)

    def test_sddm_package_step_when_binary_missing_but_installable(self):
        sandbox = self.make_sandbox()
        env, log, state, *_rest = self.make_sddm_env(sandbox, sddm_found=False)
        plan = backend.build_plan(env, build_rust=False, sddm_login=True)
        first = plan[0]
        self.assertEqual(first.kind, "run")
        self.assertEqual(Path(first.argv[0]).name, "pkexec")
        self.assertEqual(Path(first.argv[1]).name, "pacman")
        self.assertEqual(first.argv[2:], ("-S", "--needed", "--noconfirm", "sddm"))
        with self._patched(sandbox, log, state):
            backend.execute_plan(env, plan, run_commands=True)
        self.assertIn("pacman -S --needed --noconfirm sddm", "\n".join(self._calls(log)))

    def test_preflight_reports_display_manager_swap_and_theme(self):
        sandbox = self.make_sandbox()
        env, _log, _state, theme_source, *_rest = self.make_sddm_env(sandbox)
        report = backend.preflight(env)
        self.assertEqual(report.display_manager, "plasmalogin")
        self.assertEqual(report.display_manager_unit, "plasmalogin.service")
        self.assertTrue(report.sddm_swap_possible)
        self.assertTrue(report.sddm_found)
        self.assertTrue(report.sddm_theme_exists)
        self.assertEqual(report.sddm_theme_source, str(theme_source))
        payload = report.to_dict()
        self.assertEqual(payload["display_manager"], "plasmalogin")
        self.assertTrue(payload["sddm_swap_possible"])
        self.assertTrue(payload["sddm_theme_exists"])

    def test_cli_sddm_dry_run_install_uninstall_and_non_arch_refusal(self):
        sandbox = self.make_sandbox()
        env, log, state, _src, themes_dir, conf_dir, _link = self.make_sddm_env(sandbox)

        def run_cli(*args, os_release=None):
            cli_env = {
                "HOME": env.home,
                "XDG_CONFIG_HOME": env.config_home,
                "XDG_DATA_HOME": env.data_home,
                "XDG_STATE_HOME": env.state_home,
                "XDG_CACHE_HOME": str(sandbox.base / "cache"),
                "PATH": env.path,
                "PYTHONPATH": str(ROOT),
                "END4_INSTALLER_OS_RELEASE": os_release or env.os_release_path,
                "END4_INSTALLER_SDDM_THEMES_DIR": env.sddm_themes_dir,
                "END4_INSTALLER_SDDM_CONF_DIR": env.sddm_conf_dir,
                "END4_INSTALLER_DISPLAY_MANAGER_LINK": env.display_manager_link,
                "END4_INSTALLER_SDDM_THEME_SOURCE": env.sddm_theme_source,
                "END4_TEST_COMMAND_LOG": str(log),
                "END4_TEST_DM_STATE": str(state),
            }
            return subprocess.run(
                [sys.executable, str(INSTALLER), *args],
                env=cli_env, capture_output=True, text=True, timeout=120, check=False,
            )

        dry = run_cli("--dry-run", "--sddm-login", "--json", "--no-rust")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        targets = {step["target"] for step in json.loads(dry.stdout)["steps"]}
        self.assertIn(str(themes_dir / "end4-plasma" / "main.qml"), targets)
        self.assertIn(str(conf_dir / "90-end4-plasma.conf"), targets)
        self.assertFalse((themes_dir / "end4-plasma").exists(), "dry run writes nothing")

        installed = run_cli("--install", "--sddm-login", "--json", "--no-rust")
        self.assertEqual(installed.returncode, 0, installed.stderr)
        self.assertIn("Current=end4-plasma", (conf_dir / "90-end4-plasma.conf").read_text(encoding="utf-8"))

        removed = run_cli("--uninstall", "--json")
        self.assertEqual(removed.returncode, 0, removed.stderr)
        self.assertFalse((conf_dir / "90-end4-plasma.conf").exists())
        self.assertFalse((themes_dir / "end4-plasma" / "main.qml").exists())
        calls = "\n".join(self._calls(log))
        self.assertIn("disable --now sddm.service", calls)
        self.assertIn("enable plasmalogin.service", calls)

        fake = sandbox.base / "os-release-debian"
        fake.write_text('NAME="Debian"\nID=debian\n', encoding="utf-8")
        refused = run_cli("--install", "--sddm-login", "--json", "--no-rust", os_release=str(fake))
        self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
        payload = json.loads(refused.stdout)
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["display_manager"], "plasmalogin")


class CliTests(InstallerTestCase):
    def _run(self, sandbox: Sandbox, *args: str) -> subprocess.CompletedProcess:
        env = {
            "HOME": sandbox.env.home,
            "XDG_CONFIG_HOME": sandbox.env.config_home,
            "XDG_DATA_HOME": sandbox.env.data_home,
            "XDG_STATE_HOME": sandbox.env.state_home,
            "XDG_CACHE_HOME": str(sandbox.base / "cache"),
            "PATH": sandbox.env.path,
            "PYTHONPATH": str(ROOT),
            "END4_INSTALLER_OS_RELEASE": str(sandbox.os_release),
        }
        return subprocess.run(
            [sys.executable, str(INSTALLER), *args],
            env=env,
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )

    def test_preflight_json(self):
        sandbox = self.make_sandbox()
        completed = self._run(sandbox, "--preflight", "--json")
        self.assertEqual(completed.returncode, 0, completed.stderr)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload["action"], "preflight")
        self.assertTrue(payload["ok"])
        self.assertFalse(payload["installed"])
        self.assertEqual(payload["missing_required"], [])
        self.assertTrue(payload["arch"])
        self.assertIn("missing_packages", payload)
        names = {tool["name"] for tool in payload["tools"]}
        self.assertIn("qs", names)
        self.assertIn("PyQt6", names)

    def test_preflight_json_exit_code_when_blocked(self):
        sandbox = self.make_sandbox()
        (sandbox.bin / "kscreen-doctor").unlink()
        completed = self._run(sandbox, "--preflight", "--json")
        self.assertEqual(completed.returncode, 2)
        self.assertIn("kscreen-doctor", json.loads(completed.stdout)["missing_required"])

    def test_install_packages_json_success(self):
        sandbox = self.make_sandbox(with_optional=False)
        completed = self._run(sandbox, "--install-packages", "--json")
        self.assertEqual(completed.returncode, 0, completed.stderr + completed.stdout)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload["action"], "install-packages")
        self.assertTrue(payload["ok"])
        self.assertFalse(payload["cancelled"])
        for package in (*expected_rust_package(), "cliphist", "wl-clipboard", "cava", "matugen"):
            self.assertIn(package, payload["packages"])
        self.assertEqual("rust" in payload["packages"], not HAS_RELEASE_PIN)

    def test_install_packages_json_cancel_exit_preflight(self):
        sandbox = self.make_sandbox(with_optional=False)
        _write_executable(sandbox.bin / "pkexec", "#!/bin/sh\nexit 126\n")
        before = sandbox.snapshot()
        completed = self._run(sandbox, "--install-packages", "--json")
        self.assertEqual(completed.returncode, 2, completed.stderr + completed.stdout)
        payload = json.loads(completed.stdout)
        self.assertFalse(payload["ok"])
        self.assertTrue(payload["cancelled"])
        self.assertEqual(sandbox.snapshot(), before)
        self.assertFalse(Path(sandbox.env.backup_root).exists())

    def test_cli_install_uninstall_rollback_json(self):
        sandbox = self.make_sandbox()
        # Drop the optional command wrappers so the transaction runs zero
        # external commands and stays entirely inside the sandbox.
        for name in ("systemctl", "kwriteconfig6", "wl-paste"):
            (sandbox.bin / name).unlink(missing_ok=True)

        installed = self._run(sandbox, "--install", "--json", "--no-rust")
        self.assertEqual(installed.returncode, 0, installed.stderr)
        payload = json.loads(installed.stdout)
        self.assertTrue(payload["ok"])
        self.assertTrue(payload["backup_id"])
        self.assertGreater(payload["executed"], 10)
        session = Path(sandbox.env.bin_dir) / "end4-session"
        self.assertTrue(session.is_file())
        self.assertEqual(stat.S_IMODE(session.stat().st_mode), 0o755)

        removed = self._run(sandbox, "--uninstall", "--json")
        self.assertEqual(removed.returncode, 0, removed.stderr)
        removed_payload = json.loads(removed.stdout)
        self.assertTrue(removed_payload["backup_id"])
        self.assertFalse(session.exists())

        undone = self._run(sandbox, "--rollback", removed_payload["backup_id"], "--json")
        self.assertEqual(undone.returncode, 0, undone.stderr)
        self.assertTrue(json.loads(undone.stdout)["ok"])
        self.assertTrue(session.is_file())

        again = self._run(sandbox, "--rollback", removed_payload["backup_id"], "--json")
        self.assertEqual(again.returncode, 1)
        self.assertFalse(json.loads(again.stdout)["ok"])

    def test_cli_install_blocked_when_required_tool_missing(self):
        sandbox = self.make_sandbox()
        (sandbox.bin / "kwin_wayland").unlink()
        completed = self._run(sandbox, "--install", "--json")
        self.assertEqual(completed.returncode, 2)
        payload = json.loads(completed.stdout)
        self.assertFalse(payload["ok"])
        self.assertIn("kwin_wayland", payload["missing_required"])
        self.assertFalse(Path(sandbox.env.bin_dir).exists())

    def test_dry_run_json_writes_nothing(self):
        sandbox = self.make_sandbox()
        before = sandbox.snapshot()
        completed = self._run(sandbox, "--dry-run", "--json", "--no-rust")
        self.assertEqual(completed.returncode, 0, completed.stderr)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload["action"], "dry-run")
        self.assertTrue(payload["dry_run"])
        self.assertGreater(payload["count"], 10)
        self.assertEqual(sandbox.snapshot(), before)
        kinds = {step["kind"] for step in payload["steps"]}
        self.assertIn("symlink", kinds)
        self.assertIn("copy_file", kinds)
        self.assertIn("run", kinds)
        self.assertFalse(Path(sandbox.env.state_home).exists())
        for noise in DRY_RUN_NOISE:
            self.assertNotIn(noise, completed.stdout + completed.stderr)

    def test_rollback_traversal_is_structured_json_error(self):
        sandbox = self.make_sandbox()
        completed = self._run(sandbox, "--rollback", "../../escape", "--json")
        self.assertEqual(completed.returncode, 1)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload["action"], "rollback")
        self.assertFalse(payload["ok"])
        self.assertIn("error", payload)

    def test_oserror_is_structured_json_error(self):
        sandbox = self.make_sandbox()
        state = Path(sandbox.env.state_home)
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text("not a directory\n", encoding="utf-8")

        completed = self._run(sandbox, "--install", "--json", "--no-rust")
        self.assertEqual(completed.returncode, 1, completed.stderr)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload["action"], "install")
        self.assertFalse(payload["ok"])
        self.assertIn("error", payload)


class GuiTests(InstallerTestCase):
    PROBE = ROOT / "kde" / "tests" / "gui_offscreen_probe.py"

    @classmethod
    def setUpClass(cls):
        if importlib.util.find_spec("PyQt6") is None:
            raise unittest.SkipTest("PyQt6 unavailable")
        if not cls.PROBE.is_file():
            raise unittest.SkipTest(f"probe missing: {cls.PROBE}")

    def _run_probe(self, sandbox: Sandbox):
        smoke = sandbox.base / "gui-smoke.json"
        cache = sandbox.base / "cache"
        runtime = sandbox.base / "runtime"
        cache.mkdir(parents=True, exist_ok=True)
        runtime.mkdir(mode=0o700, exist_ok=True)
        config = {
            "root": sandbox.env.root,
            "home": sandbox.env.home,
            "config_home": sandbox.env.config_home,
            "data_home": sandbox.env.data_home,
            "state_home": sandbox.env.state_home,
            "bin_dir": sandbox.env.bin_dir,
            "path": sandbox.env.path,
            "os_release": str(sandbox.os_release),
            "smoke_path": str(smoke),
        }
        environ = {
            "HOME": sandbox.env.home,
            "XDG_CONFIG_HOME": sandbox.env.config_home,
            "XDG_DATA_HOME": sandbox.env.data_home,
            "XDG_STATE_HOME": sandbox.env.state_home,
            "XDG_CACHE_HOME": str(cache),
            "XDG_RUNTIME_DIR": str(runtime),
            "PATH": sandbox.env.path,
            "PYTHONPATH": str(ROOT),
            "END4_INSTALLER_OS_RELEASE": str(sandbox.os_release),
            "QT_QPA_PLATFORM": "offscreen",
            "QT_LOGGING_RULES": "*.debug=false",
            "NO_COLOR": "1",
        }
        completed = subprocess.run(
            [sys.executable, str(self.PROBE)],
            input=json.dumps(config),
            env=environ,
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
        return completed, smoke

    def test_gui_offscreen_navigation_and_preview(self):
        sandbox = self.make_sandbox()
        completed, _smoke = self._run_probe(sandbox)
        self.assertEqual(completed.returncode, 0, completed.stderr + "\n" + completed.stdout)
        report = json.loads(completed.stdout)
        self.assertTrue(report["ok"], report)
        self.assertEqual(report["pages"], 4)
        self.assertEqual(report["initial_page"], 0)
        self.assertEqual(
            report["preflight_rows"], len(backend.REQUIRED_TOOLS) + len(backend.OPTIONAL_TOOLS)
        )
        self.assertEqual(report["page_after_continue"], 1)
        self.assertEqual(report["mode"], "install")
        self.assertGreater(report["plan_rows"], 10)
        self.assertEqual(report["plan_rows"], report["expected_plan_rows"])
        self.assertEqual(report["uninstall_rows"], 0)  # nothing installed yet
        self.assertFalse(report["rust_enabled_uninstall"])
        self.assertFalse(report["sddm_checked_default"])  # safe default: No
        self.assertEqual(
            report["sddm_question"],
            "Replace Plasma Login Manager with SDDM and install the end4-plasma theme?",
        )
        self.assertIn("graphical login can be unreachable", report["sddm_risk"])
        self.assertFalse(report["sddm_enabled_uninstall"])
        self.assertEqual(report["plan_rows_restored"], report["expected_plan_rows"])
        self.assertFalse(report["rollback_enabled"])
        self.assertEqual(report["progress"], 0)
        self.assertEqual(report["summary_page"], 3)
        # A preview-only run must never write installer artifacts.
        self.assertFalse((Path(sandbox.env.config_home) / "quickshell" / "end4-pC").exists())
        self.assertFalse((Path(sandbox.env.state_home) / "end4-installer").exists())
        self.assertFalse((Path(sandbox.env.bin_dir) / "end4-session").exists())

    def test_gui_smoke_report(self):
        sandbox = self.make_sandbox()
        completed, smoke = self._run_probe(sandbox)
        self.assertEqual(completed.returncode, 0, completed.stderr + "\n" + completed.stdout)
        report = json.loads(completed.stdout)
        self.assertTrue(report["ok"], report)
        self.assertTrue(smoke.is_file())
        payload = report["smoke"]
        self.assertTrue(payload["ok"], payload)
        self.assertGreater(payload["plan_steps"], 10)
        self.assertEqual(payload["pages"], ["preflight", "options", "progress", "summary"])
        self.assertEqual(
            payload["preflight_tools"], len(backend.REQUIRED_TOOLS) + len(backend.OPTIONAL_TOOLS)
        )
        self.assertNotIn("traceback", payload)
        self.assertTrue(payload["arch"], payload)
        self.assertEqual(payload["missing_packages"], [*expected_rust_package(), "cava"], payload)
        self.assertTrue(payload["packages_button_visible"], payload)
        self.assertFalse((Path(sandbox.env.state_home) / "end4-installer").exists())


if __name__ == "__main__":
    unittest.main()
