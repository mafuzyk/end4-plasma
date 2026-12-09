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
        self.sandbox = self.make_sandbox(with_optional=True)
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
        self.base_install = backend.execute_plan(self.env, backend.build_plan(self.env, build_rust=False))
        self.addCleanup(mock.patch.stopall)
        mock.patch.object(updater, "UPSTREAM", self.remote).start()

    def advance(self):
        self.version.write_text("// v2\n")
        helper = Path(self.remote) / "kde" / "bin" / backend.BIN_SCRIPTS[0]
        with helper.open("a") as stream:
            stream.write("\n# v2\n")
        git(self.remote, "commit", "-am", "v2")
        return helper

    def migrate(self, *, matching_link=False, mixed=False):
        """Start a real install with matching manual files and no ownership history."""
        self.assertTrue(backend.rollback_backup(self.env, self.base_install.backup_id).ok)
        plan = backend.build_plan(self.env, build_rust=False)
        for step in plan:
            path = Path(step.target)
            if mixed and path.name in {"end4-session", "end4-kwin-bridge", "metadata.json"}:
                continue  # these three and the activation link are installer-created
            if step.kind in {"copy_file", "write_file"}:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(backend._desired_bytes(step))
                path.chmod(step.mode)
            elif step.kind == "symlink" and matching_link:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.symlink_to(step.source)
        result = backend.execute_plan(self.env, plan)
        manifest = backend.load_manifest(self.env, result.backup_id)
        # v0.1.0 compared content AND mode, but only persisted the hash.
        for entry in manifest["entries"]:
            if entry["action"] == "unchanged":
                entry.pop("installed_mode", None)
                entry.pop("result_state", None)
        backend._save_manifest(self.env, manifest)
        return manifest

    def test_legacy_update_preserves_manual_files_on_rollback_and_uninstall(self):
        manifest = self.migrate(matching_link=True)
        helper = self.advance()
        path = Path(self.env.bin_dir) / helper.name
        original = path.read_bytes()
        untouched = Path(self.env.bin_dir) / backend.BIN_SCRIPTS[1]
        self.assertFalse(any(
            step.target in {str(path), str(untouched), str(self.link)}
            for step in backend.plan_uninstall(self.env)))
        self.assertTrue(any(e["target"] == str(path) and e["action"] == "unchanged"
                            for e in manifest["entries"]))
        candidate = updater.stage(self.env)
        result = updater.apply(self.env, candidate)
        self.assertEqual(path.read_bytes(), helper.read_bytes())
        self.assertTrue(backend.rollback_backup(self.env, result.backup_id).ok)
        self.assertEqual(path.read_bytes(), original)
        self.assertEqual(self.link.resolve(), self.source / "shell")
        updater.apply(self.env, candidate)
        backend.execute_plan(self.env, backend.plan_uninstall(self.env))
        self.assertEqual(path.read_bytes(), original)
        self.assertEqual(path.stat().st_mode & 0o7777, 0o755)
        self.assertTrue(untouched.is_file())
        self.assertEqual(self.link.resolve(), self.source / "shell")

    def test_legacy_old_updater_can_use_new_candidate_backend(self):
        manifest = self.migrate(mixed=True)
        targets = [e for e in manifest["entries"] if e["kind"] in {"copy_file", "write_file", "symlink"}]
        self.assertEqual((sum(e["action"] == "unchanged" for e in targets), len(targets)), (11, 15))
        self.advance()
        candidate = updater.stage(self.env)
        # Mirror v0.1.0: its own activation link lookup considered only
        # created/replaced; all other lookups execute in the staged backend.
        def old_owned(env, path, b=backend):
            b._verify_confined(env, path)
            if b is backend:
                entry = next((e for e in targets if e["target"] == path
                              and e["action"] in {"created", "replaced"}), {})
            else:
                entry = b._prior_managed_entry(env, path, "")
            return bool(entry) and b._target_matches_installed(path, entry)

        with mock.patch.object(updater, "_owned", side_effect=old_owned):
            updater.apply(self.env, candidate)
        self.assertEqual((self.link / "shell.qml").read_text(), "// v2\n")

    def test_legacy_modified_untracked_and_unverified_files_still_block_update(self):
        manifest = self.migrate()
        self.advance()
        candidate = updater.stage(self.env)
        path = Path(self.env.bin_dir) / backend.BIN_SCRIPTS[0]
        original = path.read_bytes()
        entry = next(e for e in manifest["entries"] if e.get("target") == str(path))

        def refused():
            with self.assertRaisesRegex(updater.UpdateError, "modified or unmanaged"):
                updater.apply(self.env, candidate)
            self.assertEqual(self.link.resolve(), self.source / "shell")

        path.chmod(0o700)
        refused()
        path.chmod(0o755)
        path.write_bytes(original + b"# local edit")
        refused()
        path.unlink()
        path.symlink_to(self.source / "kde" / "bin" / path.name)
        refused()
        path.unlink()
        path.write_bytes(original)
        path.chmod(0o755)
        saved = entry.pop("installed_sha256")
        backend._save_manifest(self.env, manifest)
        refused()
        entry["installed_sha256"] = saved
        manifest["entries"].remove(entry)
        backend._save_manifest(self.env, manifest)
        refused()

    def test_legacy_unknown_mode_path_is_not_inferred_from_its_basename(self):
        manifest = self.migrate()
        path = Path(self.env.bin_dir) / backend.BIN_SCRIPTS[0]
        lookalike = Path(self.env.config_home) / path.name
        shutil.copy2(path, lookalike)
        entry = next(e for e in manifest["entries"] if e.get("target") == str(path))
        manifest["entries"].append({**entry, "target": str(lookalike)})
        backend._save_manifest(self.env, manifest)
        self.assertFalse(updater._owned(self.env, str(lookalike)))
        self.assertTrue(updater._owned(self.env, str(path)))

    def test_new_unchanged_receipt_records_mode_and_is_not_owned_for_uninstall(self):
        self.migrate()
        path = str(Path(self.env.bin_dir) / backend.BIN_SCRIPTS[0])
        result = backend.execute_plan(self.env, backend.build_plan(self.env, build_rust=False))
        latest = backend.load_manifest(self.env, result.backup_id)
        entry = next(e for e in latest["entries"] if e.get("target") == path)
        self.assertEqual((entry["action"], entry["installed_mode"]), ("unchanged", 0o755))
        self.assertFalse(any(s.target == path for s in backend.plan_uninstall(self.env)))
        entry["installed_mode"] = 0o700
        backend._save_manifest(self.env, latest)
        self.assertFalse(updater._owned(self.env, path))  # never fall back to stale evidence

    def test_legacy_evidence_cannot_cross_uninstall_or_rollback(self):
        manifest = self.migrate(matching_link=True)
        path = str(Path(self.env.bin_dir) / backend.BIN_SCRIPTS[0])
        self.assertTrue(updater._owned(self.env, path))
        for changes in ({"rolled_back": True}, {"completed": False}, {"mode": "uninstall"}):
            with self.subTest(changes=changes):
                backend._save_manifest(self.env, {**manifest, **changes})
                self.assertFalse(updater._owned(self.env, path))
        backend._save_manifest(self.env, manifest)
        self.link.unlink()
        self.link.symlink_to(self.remote)
        with self.assertRaisesRegex(updater.UpdateError, "installer-managed"):
            updater.stage(self.env)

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
