import importlib.util
import os
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
THEME = ROOT / "kde/login/sddm-theme/end4-plasma"
spec = importlib.util.spec_from_file_location(
    "selector", ROOT / "shell/scripts/greeter/sddm_bundled_preset.py")
selector = importlib.util.module_from_spec(spec)


class SddmBundledPresetTests(unittest.TestCase):
    def setUp(self):
        spec.loader.exec_module(selector)

    def test_only_exact_bundled_pixels_are_authorized_assets(self):
        light = THEME / "wallpaper-light-blurred.jpg"
        dark = THEME / "wallpaper-blurred.jpg"
        self.assertTrue(selector.is_bundled_light(light))
        self.assertFalse(selector.is_bundled_light(dark))
        with tempfile.TemporaryDirectory() as d:
            fake = Path(d) / light.name
            fake.write_bytes(b"0" * light.stat().st_size)
            self.assertFalse(selector.is_bundled_light(fake))
            fake.write_bytes(light.read_bytes())
            self.assertTrue(selector.is_bundled_light(fake))
        self.assertFalse(selector.is_bundled_light(Path("/nonexistent")))

    def test_mode_only_publish_and_no_symlink_or_hardlink_targets(self):
        with tempfile.TemporaryDirectory() as d:
            marker = Path(d) / "light"
            marker.touch(mode=0o600)
            self.assertTrue(selector.publish(marker, True))
            self.assertEqual(marker.stat().st_mode & 0o777, 0o644)
            self.assertTrue(selector.publish(marker, False))
            self.assertEqual(marker.stat().st_mode & 0o777, 0o600)
            self.assertEqual(marker.read_bytes(), b"")
            second = Path(d) / "alias"
            os.link(marker, second)
            self.assertFalse(selector.publish(marker, True))
            second.unlink()
            second.symlink_to(marker)
            self.assertFalse(selector.publish(second, True))
            self.assertEqual(marker.stat().st_mode & 0o777, 0o600)
