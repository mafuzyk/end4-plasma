"""Regression tests for preset mode selection and terminal palette injection.

These run the real shell scripts against throwaway HOME/XDG trees. They cover
the 2026-12-08 regressions:

* A legacy OLED preset (no ``_presetMeta.mode``) was regenerated with the
  current light system mode, producing a light palette over a forced-black
  shell and 1.07-1.99 contrast ratios.
* ``applycolor.sh`` wrote OSC palette sequences to every ``/dev/pts/*``,
  including kwrited's open-but-unattached PTY, which turned each write into a
  "Local System Message Service" desktop notification.
"""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PRESETS_SCRIPT = ROOT / "shell" / "scripts" / "presets.sh"
BUNDLED_PRESET = ROOT / "shell" / "defaults" / "presets" / "plasma-material.json"
CONFIG_LIB = ROOT / "shell" / "scripts" / "lib" / "config.sh"
APPLYCOLOR_SCRIPT = ROOT / "shell" / "scripts" / "colors" / "applycolor.sh"


def write_executable(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)


class PresetModeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="end4-preset-mode-")
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.config_dir = self.home / ".config" / "illogical-impulse"
        self.config_dir.mkdir(parents=True)
        self.scripts = self.root / "scripts"
        (self.scripts / "colors").mkdir(parents=True)
        (self.scripts / "lib").mkdir(parents=True)
        shutil.copy2(PRESETS_SCRIPT, self.scripts / "presets.sh")
        bundled_dir = self.root / "defaults" / "presets"
        bundled_dir.mkdir(parents=True)
        self.bundled = bundled_dir / BUNDLED_PRESET.name
        shutil.copy2(BUNDLED_PRESET, self.bundled)
        shutil.copy2(CONFIG_LIB, self.scripts / "lib" / "config.sh")
        self.switchwall_log = self.root / "switchwall.log"
        write_executable(
            self.scripts / "colors" / "switchwall.sh",
            '#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "$SWITCHWALL_LOG"\n',
        )
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.gsettings_mode = "prefer-light"
        write_executable(
            self.bin / "gsettings",
            '#!/usr/bin/env bash\n'
            'if [ "$1" = get ]; then printf "\'%s\'\\n" "$GSETTINGS_MODE"; fi\n',
        )
        self.write_config({"appearance": {"uiBackground": "themed"}})

    def tearDown(self) -> None:
        self.temp.cleanup()

    def env(self) -> dict[str, str]:
        env = dict(os.environ)
        env["HOME"] = str(self.home)
        env["XDG_CONFIG_HOME"] = str(self.home / ".config")
        env["SWITCHWALL_LOG"] = str(self.switchwall_log)
        env["GSETTINGS_MODE"] = self.gsettings_mode
        env["PATH"] = f"{self.bin}:{env.get('PATH', '')}"
        return env

    def write_config(self, data: dict) -> None:
        (self.config_dir / "config.json").write_text(json.dumps(data), encoding="utf-8")

    def write_preset(self, name: str, data: dict) -> None:
        presets = self.config_dir / "presets"
        presets.mkdir(parents=True, exist_ok=True)
        (presets / f"{name}.json").write_text(json.dumps(data), encoding="utf-8")

    def apply(self, name: str) -> str:
        subprocess.run(
            ["bash", str(self.scripts / "presets.sh"), "--apply", name],
            env=self.env(),
            check=True,
            capture_output=True,
            text=True,
        )
        return self.switchwall_log.read_text(encoding="utf-8").strip()

    def run_presets(self, *args: str, check: bool = True) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", str(self.scripts / "presets.sh"), *args],
            env=self.env(), check=check, capture_output=True, text=True,
        )

    def test_fresh_config_gets_bundled_preset(self) -> None:
        config = self.config_dir / "config.json"
        config.unlink()
        initialized = self.run_presets("--init-default")
        self.assertEqual(initialized.stdout.strip(), "created")
        expected = json.loads(self.bundled.read_text(encoding="utf-8"))
        del expected["_presetMeta"]
        self.assertEqual(json.loads(config.read_text(encoding="utf-8")), expected)
        bar = expected["bar"]
        self.assertTrue(bar["bottom"])
        self.assertTrue(bar["showBackground"])
        self.assertEqual(bar["cornerStyle"], 5)  # Full-width Panel, not M3 islands.
        self.assertEqual(bar["borderless"], "separated")
        self.assertEqual(bar["layouts"]["leftLayout"], ["launcherButton", "docktoPanel"])
        self.assertEqual(bar["layouts"]["rightLayout"], ["sysTray", "systemIcons", "clockWidget"])
        styles = {style["widget"]: style for style in bar["widgetStyles"]}
        for widget in ("launcherButton", "sysTray", "systemIcons", "clockWidget"):
            self.assertGreater(styles[widget]["radius"], 0)
        self.assertEqual(styles["docktoPanel"]["color"], "transparent")
        self.assertFalse(expected["dock"]["enable"])
        self.assertEqual(expected["background"]["widgets"]["clock"]["style"], "digital")
        self.assertTrue(expected["background"]["widgets"]["clock"]["digital"]["showDate"])
        self.assertFalse(self.switchwall_log.exists())

    def test_initialization_never_changes_partial_existing_config(self) -> None:
        config = self.config_dir / "config.json"
        previous = b'{ "bar": {"bottom":false}, "audio": {"volume":40} }\n'
        config.write_bytes(previous)
        initialized = self.run_presets("--init-default")
        self.assertEqual(initialized.stdout, "")
        self.assertEqual(config.read_bytes(), previous)
        self.assertFalse(self.switchwall_log.exists())

    def test_initialization_keeps_user_config_symlink(self) -> None:
        config = self.config_dir / "config.json"
        config.unlink()
        target = self.config_dir / "missing-user-config.json"
        config.symlink_to(target)
        self.run_presets("--init-default")
        self.assertEqual(config.readlink(), target)
        self.assertFalse(target.exists())

    def test_default_can_be_reapplied_after_a_custom_preset(self) -> None:
        wallpaper = self.home / "current-wallpaper.png"
        wallpaper.touch()
        self.write_config({
            "background": {"wallpaperPath": str(wallpaper)},
            "dock": {"pinnedApps": ["fixture-app"]},
            "bar": {"weather": {"city": "fixture-city"}, "screenList": ["fixture-output"]},
        })
        self.write_preset("different", {"bar": {"bottom": False}, "dock": {"enable": True}})
        self.run_presets("--apply-default")
        self.run_presets("--apply", "different")
        config = self.config_dir / "config.json"
        self.assertFalse(json.loads(config.read_text(encoding="utf-8"))["bar"]["bottom"])
        self.run_presets("--apply-default")
        switched = json.loads(config.read_text(encoding="utf-8"))
        self.assertTrue(switched["bar"]["bottom"])
        self.assertEqual(switched["bar"]["cornerStyle"], 5)
        self.assertEqual(switched["bar"]["borderless"], "separated")
        self.assertEqual(switched["bar"]["layouts"]["rightLayout"][-1], "clockWidget")
        self.assertFalse(switched["dock"]["enable"])
        self.assertEqual(switched["dock"]["pinnedApps"], ["fixture-app"])
        self.assertEqual(switched["bar"]["weather"]["city"], "fixture-city")
        self.assertEqual(switched["bar"]["screenList"], ["fixture-output"])
        self.assertEqual(switched["background"]["wallpaperPath"], str(wallpaper))
        regenerate = f"--noswitch --image {wallpaper}"
        self.assertEqual(self.switchwall_log.read_text(encoding="utf-8").splitlines(),
                         [regenerate, "--noswitch", regenerate])

    def test_reapplying_default_without_wallpaper_does_not_set_one(self) -> None:
        self.run_presets("--apply-default")
        data = json.loads((self.config_dir / "config.json").read_text(encoding="utf-8"))
        self.assertNotIn("wallpaperPath", data["background"])
        self.assertFalse(self.switchwall_log.exists())

    def test_invalid_bundled_preset_does_not_overwrite_active_config(self) -> None:
        self.bundled.write_text("[]", encoding="utf-8")
        config = self.config_dir / "config.json"
        before = config.read_bytes()
        self.assertNotEqual(self.run_presets("--apply-default", check=False).returncode, 0)
        self.assertEqual(config.read_bytes(), before)
        self.assertFalse(self.switchwall_log.exists())

    def test_legacy_oled_preset_forces_dark(self) -> None:
        self.write_preset("ryuko", {"appearance": {"uiBackground": "oled"}})
        self.assertEqual(self.apply("ryuko"), "--mode dark --noswitch")

    def test_legacy_themed_preset_keeps_implicit_mode(self) -> None:
        self.write_preset("light", {"appearance": {"uiBackground": "themed"}})
        self.assertEqual(self.apply("light"), "--noswitch")

    def test_explicit_mode_wins(self) -> None:
        self.write_preset("explicit", {"_presetMeta": {"mode": "light"}, "appearance": {"uiBackground": "oled"}})
        self.assertEqual(self.apply("explicit"), "--mode light --noswitch")

    def test_save_records_current_mode(self) -> None:
        self.gsettings_mode = "prefer-dark"
        subprocess.run(
            ["bash", str(self.scripts / "presets.sh"), "--save", "saved"],
            env=self.env(),
            check=True,
            capture_output=True,
            text=True,
        )
        saved = json.loads((self.config_dir / "presets" / "saved.json").read_text(encoding="utf-8"))
        self.assertEqual(saved["_presetMeta"]["mode"], "dark")

    def test_save_oled_records_dark_even_when_system_is_light(self) -> None:
        self.write_config({"appearance": {"uiBackground": "oled"}})
        subprocess.run(
            ["bash", str(self.scripts / "presets.sh"), "--save", "oled"],
            env=self.env(),
            check=True,
            capture_output=True,
            text=True,
        )
        saved = json.loads((self.config_dir / "presets" / "oled.json").read_text(encoding="utf-8"))
        self.assertEqual(saved["_presetMeta"]["mode"], "dark")


class ApplyColorTtyTests(unittest.TestCase):
    def test_only_controlling_terminal_ptys_are_written(self) -> None:
        temp = tempfile.TemporaryDirectory(prefix="end4-applycolor-")
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        config = root / "config"
        state = root / "state"
        cache = root / "cache"
        pts = root / "pts"
        for path in (config / "quickshell" / "end4-pC", state / "quickshell" / "user" / "generated", cache, pts):
            path.mkdir(parents=True, exist_ok=True)
        (config / "illogical-impulse").mkdir(parents=True)
        (config / "illogical-impulse" / "config.json").write_text(
            json.dumps({"appearance": {"wallpaperTheming": {"enableTerminal": True}}}),
            encoding="utf-8",
        )
        (state / "quickshell" / "user" / "generated" / "material_colors.scss").write_text(
            "$term0: #AABBCC;\n$term1: #112233;\n", encoding="utf-8"
        )
        # 1 mimics kwrited: the device exists but no process uses it as its
        # controlling terminal. 2 is a real interactive terminal.
        (pts / "1").write_text("", encoding="utf-8")
        (pts / "2").write_text("", encoding="utf-8")

        bin_dir = root / "bin"
        bin_dir.mkdir()
        write_executable(
            bin_dir / "ps",
            '#!/usr/bin/env bash\nif [ "$1" = "-eo" ]; then printf "pts/2\\n"; else exec /usr/bin/ps "$@"; fi\n',
        )
        write_executable(bin_dir / "pgrep", '#!/usr/bin/env bash\nexit 1\n')

        env = dict(os.environ)
        env.update(
            {
                "XDG_CONFIG_HOME": str(config),
                "XDG_STATE_HOME": str(state),
                "XDG_CACHE_HOME": str(cache),
                "END4_PTS_DIR": str(pts),
                "PATH": f"{bin_dir}:{env.get('PATH', '')}",
            }
        )
        subprocess.run(
            ["bash", str(APPLYCOLOR_SCRIPT)],
            env=env,
            check=True,
            capture_output=True,
            text=True,
        )
        deadline = time.time() + 5
        while time.time() < deadline and not (pts / "2").read_text(encoding="utf-8"):
            time.sleep(0.05)
        self.assertEqual((pts / "1").read_text(encoding="utf-8"), "", "kwrited-like PTY must not receive OSC sequences")
        self.assertIn("]4;0;", (pts / "2").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
