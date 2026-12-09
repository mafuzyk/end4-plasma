"""Exercise a real Git remote and real installer manifests in a throwaway HOME."""
from pathlib import Path
import hashlib
import json
import shutil
import subprocess
from dataclasses import replace
from unittest import mock

from test_installer import ROOT, InstallerTestCase, backend
from kde.installer import updater


def git(cwd, *args):
    return subprocess.check_output(
        ["git", "-C", str(cwd), *args], text=True, stderr=subprocess.PIPE).strip()


class UpdaterTests(InstallerTestCase):
    def setUp(self):
        self.sandbox = self.make_sandbox(with_optional=False)
        upstream = self.sandbox.base / "upstream"
        upstream.mkdir()
        for name in ("bin", "bridge-rs", "kwin", "systemd", "installer"):
            shutil.copytree(ROOT / "kde" / name, upstream / "kde" / name)
        (upstream / "shell").mkdir()
        self.version = upstream / "shell" / "shell.qml"
        self.version.write_text("// v1\n")
        git(upstream, "init", "-b", "main")
        git(upstream, "config", "user.name", "Updater QA")
        git(upstream, "config", "user.email", "qa@example.invalid")
        git(upstream, "add", ".")
        git(upstream, "commit", "-m", "v1")
        self.remote = str(upstream)
        self.source = self.sandbox.base / "installed-checkout"
        subprocess.run(["git", "clone", "--quiet", self.remote, str(self.source)], check=True)
        self.env = replace(self.sandbox.env, root=str(self.source))
        self.link = Path(self.env.config_home) / "quickshell" / "end4-pC"
        backend.execute_plan(self.env, backend.build_plan(self.env, build_rust=False))
        self.addCleanup(mock.patch.stopall)
        mock.patch.object(updater, "UPSTREAM", self.remote).start()

    def advance(self):
        self.version.write_text("// v2\n")
        helper = Path(self.remote) / "kde" / "bin" / backend.BIN_SCRIPTS[0]
        with helper.open("a") as stream:
            stream.write("\n# v2\n")
        git(self.remote, "commit", "-am", "v2")
        return helper

    def test_staged_update_preserves_old_source_and_can_roll_back(self):
        helper = self.advance()
        current = git(self.source, "rev-parse", "HEAD")
        candidate = updater.stage(self.env)
        self.assertEqual(git(self.source, "rev-parse", "HEAD"), current)
        self.assertEqual(self.link.resolve(), self.source / "shell")
        result = updater.apply(self.env, candidate)
        self.assertEqual((self.link / "shell.qml").read_text(), "// v2\n")
        installed = Path(self.env.bin_dir) / helper.name
        self.assertTrue(installed.read_text().endswith("# v2\n"))
        self.assertEqual((self.source / "shell" / "shell.qml").read_text(), "// v1\n")
        self.assertFalse(backend.load_manifest(self.env, result.backup_id)["commands"])
        self.assertTrue(backend.rollback_backup(self.env, result.backup_id).ok)
        self.assertEqual(self.link.resolve(), self.source / "shell")
        self.assertFalse(installed.read_text().endswith("# v2\n"))

    def test_dirty_foreign_or_diverged_checkout_cannot_update(self):
        (self.source / "untracked").touch()
        with self.assertRaisesRegex(updater.UpdateError, "local changes"):
            updater.stage(self.env)
        (self.source / "untracked").unlink()
        git(self.source, "remote", "set-url", "origin", str(self.source))
        with self.assertRaisesRegex(updater.UpdateError, "origin"):
            updater.stage(self.env)
        git(self.source, "remote", "set-url", "origin", self.remote)
        git(self.source, "-c", "user.name=Updater QA", "-c", "user.email=qa@example.invalid",
            "commit", "--allow-empty", "-m", "local commit")
        self.advance()
        with self.assertRaisesRegex(updater.UpdateError, "fast-forward"):
            updater.stage(self.env)
        self.assertEqual(self.link.resolve(), self.source / "shell")

    def test_preserves_modified_installed_file_and_rechecks_after_staging(self):
        helper = self.advance()
        candidate = updater.stage(self.env)
        path = Path(self.env.bin_dir) / helper.name
        path.write_text("# kept local edit\n")
        with self.assertRaisesRegex(updater.UpdateError, "modified or unmanaged"):
            updater.apply(self.env, candidate)
        self.assertEqual(path.read_text(), "# kept local edit\n")
        self.assertEqual(self.link.resolve(), self.source / "shell")

    def test_already_current_and_non_managed_link(self):
        self.assertIsNone(updater.stage(self.env))
        self.link.unlink()
        self.link.symlink_to(Path(self.remote) / "shell")
        with self.assertRaisesRegex(updater.UpdateError, "installer-managed"):
            updater.stage(self.env)

    def test_staging_nothing_a_second_time_after_activation(self):
        self.advance()
        update = updater.stage(self.env)
        updater.apply(self.env, update)
        self.assertIsNone(updater.stage(replace(self.env, root=str(update.path))))

    def test_failed_file_transaction_restores_installed_helpers(self):
        helper = self.advance()
        update = updater.stage(self.env)
        b = updater._candidate_backend(update.path)
        original_apply = b._apply_step

        def fail_at_activation(env, step, entry, run_commands):
            if step.kind == "symlink" and step.target == str(self.link):
                raise b.StepFailed("injected write failure")
            return original_apply(env, step, entry, run_commands)

        with mock.patch.object(updater, "_candidate_backend", return_value=b):
            with mock.patch.object(b, "_apply_step", side_effect=fail_at_activation):
                with self.assertRaisesRegex(updater.UpdateError, "injected write failure"):
                    updater.apply(self.env, update)
        self.assertEqual(self.link.resolve(), self.source / "shell")
        self.assertFalse((Path(self.env.bin_dir) / helper.name).read_text().endswith("# v2\n"))

    def test_updater_reuses_pinned_elf_on_a_host_without_cargo(self):
        elf = b"\x7fELF\x02\x01" + bytes(12) + b"\x3e\x00" + b"fixture"
        artifact = self.sandbox.base / "bridge"
        artifact.write_bytes(elf)
        payload = {"tag": "v0.1.0-preview.1", "sha256": hashlib.sha256(elf).hexdigest(), "size": len(elf)}
        self.advance()
        pin = Path(self.remote) / "kde/bridge-rs/release-binary.json"
        pin.write_text(json.dumps(payload))
        git(self.remote, "add", str(pin))
        git(self.remote, "commit", "-m", "pin a prebuilt bridge")
        asset = backend.ReleaseBridge(**payload)
        with mock.patch.object(backend, "release_bridge", return_value=asset):
            base_plan = backend.build_plan(self.env, bridge_file=str(artifact))
            backend.execute_plan(self.env, base_plan)
        self.assertFalse(self.env.which("cargo"))
        candidate = updater.stage(self.env)
        result = updater.apply(self.env, candidate, bridge_file=str(artifact))
        self.assertEqual((self.link / "shell.qml").read_text(), "// v2\n")
        self.assertEqual((Path(self.env.bin_dir) / "end4-kwin-bridge").read_bytes(), elf)
        self.assertFalse(backend.load_manifest(self.env, result.backup_id)["commands"])
        self.assertTrue(backend.rollback_backup(self.env, result.backup_id).ok)
        self.assertEqual(self.link.resolve(), self.source / "shell")
