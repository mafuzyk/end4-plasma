"""Release assets are verified before a transaction touches the installation."""
from dataclasses import replace
from io import BytesIO
from pathlib import Path
from unittest import mock
import hashlib
import json
import urllib.error

from test_installer import InstallerTestCase, backend


class PrebuiltBridgeTests(InstallerTestCase):
    def setUp(self):
        self.sandbox = self.make_sandbox()
        self.env = self.sandbox.env
        # Minimal ELF identifying bytes; fixture is never executed.
        self.payload = b"\x7fELF\x02\x01" + bytes(12) + b"\x3e\x00" + b"fixture"
        self.binary = self.sandbox.base / "bridge"
        self.binary.write_bytes(self.payload)
        self.asset = backend.ReleaseBridge("v0.1.0-preview.1", hashlib.sha256(self.payload).hexdigest(),
                                           len(self.payload))

    def test_default_release_plan_avoids_cargo_and_explicit_source_stays_available(self):
        with mock.patch.object(backend, "release_bridge", return_value=self.asset):
            self.assertNotIn("rust", backend.preflight(self.env).missing_packages)
            plan = backend.build_plan(self.env, bridge_file=str(self.binary))
            self.assertFalse(any(s.tool == "cargo" for s in plan))
            bridge, = [s for s in plan if s.release_bridge is not None]
            self.assertEqual(bridge.release_bridge, self.asset)
            self.assertIn("/v0.1.0-preview.1/", self.asset.url)
            result = backend.execute_plan(self.env, plan)
            self.assertEqual((Path(self.env.bin_dir) / "end4-kwin-bridge").read_bytes(), self.payload)
            self.assertTrue(backend.rollback_backup(self.env, result.backup_id).ok)
            with self.assertRaisesRegex(backend.InstallerError, "Cargo"):
                backend.build_plan(self.env, build_from_source=True)
            python_plan = backend.build_plan(self.env, build_rust=False)
            self.assertFalse(any(s.release_bridge for s in python_plan))

    def test_bad_asset_fails_before_any_installer_write(self):
        before = self.sandbox.snapshot()
        with mock.patch.object(backend, "release_bridge", return_value=self.asset):
            plan = backend.build_plan(self.env, bridge_file=str(self.binary))
        self.binary.write_bytes(self.payload[:-1] + b"X")
        with self.assertRaisesRegex(backend.InstallerError, "SHA-256"):
            backend.execute_plan(self.env, plan)
        self.assertEqual(self.sandbox.snapshot(), before)

    def test_missing_official_asset_never_falls_back_or_writes(self):
        before = self.sandbox.snapshot()
        with mock.patch.object(backend, "release_bridge", return_value=self.asset):
            plan = backend.build_plan(self.env)
        with mock.patch.object(backend, "_open_release_asset", side_effect=urllib.error.URLError("offline")):
            with self.assertRaisesRegex(backend.InstallerError, "download"):
                backend.execute_plan(self.env, plan)
        self.assertEqual(self.sandbox.snapshot(), before)

    def test_official_download_is_bounded_and_verified(self):
        with mock.patch.object(backend, "_open_release_asset", return_value=BytesIO(self.payload)) as download:
            self.assertEqual(backend._bridge_bytes(self.asset), self.payload)
            download.assert_called_once_with(self.asset.url)
        with mock.patch.object(backend, "_open_release_asset", return_value=BytesIO(self.payload + b"x")):
            with self.assertRaisesRegex(backend.InstallerError, "size"):
                backend._bridge_bytes(self.asset)
        for url in ("http://github.com/file", "https://attacker.invalid/file",
                    "https://github.com@attacker.invalid/file", "https://github.com:1234/file"):
            self.assertFalse(backend._allowed_bridge_url(url))
        self.assertTrue(backend._allowed_bridge_url("https://release-assets.githubusercontent.com/file"))

    def test_manifest_validates_pinned_tag_and_digest(self):
        stage = self.sandbox.base / "test-source"
        manifest = stage / "kde/bridge-rs/release-binary.json"
        manifest.parent.mkdir(parents=True)
        env = replace(self.env, root=str(stage))
        record = {"tag": self.asset.tag, "sha256": self.asset.sha256, "size": self.asset.size}
        manifest.write_text(json.dumps(record))
        self.assertEqual(backend.release_bridge(env), self.asset)
        record["tag"] = "latest"
        manifest.write_text(json.dumps(record))
        with self.assertRaisesRegex(backend.InstallerError, "manifest"):
            backend.release_bridge(env)
