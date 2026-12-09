"""Unit tests for kde/bin/end4-plasma-settings.

Run with:
    python3 -m unittest discover -s kde/tests -p 'test_*.py'
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

HELPER = Path(__file__).resolve().parents[1] / "bin" / "end4-plasma-settings"


def load_helper() -> object:
    loader = importlib.machinery.SourceFileLoader("end4_plasma_settings_under_test", str(HELPER))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class FakeDbus:
    """Records D-Bus calls and behaves like the KWin 6 / KDE D-Bus surface."""

    DEFAULT_POINTERS = [
        {
            "name": "Logitech Mouse",
            "vendor": 1133,
            "product": 49271,
            "touchpad": False,
            "pointerAcceleration": 0.0,
            "pointerAccelerationProfileFlat": False,
            "naturalScroll": False,
            "leftHanded": False,
            "isVirtual": False,
        },
        {
            "name": "Synaptics Touchpad",
            "vendor": 1739,
            "product": 52833,
            "touchpad": True,
            "pointerAcceleration": 0.2,
            "pointerAccelerationProfileFlat": True,
            "naturalScroll": True,
            "leftHanded": False,
            "isVirtual": False,
            "tapToClick": True,
            "disableWhileTyping": True,
        },
        {
            "name": "Virtual Mouse",
            "vendor": 0,
            "product": 0,
            "touchpad": False,
            "pointerAcceleration": 0.0,
            "pointerAccelerationProfileFlat": False,
            "naturalScroll": False,
            "leftHanded": False,
            "isVirtual": True,
        },
    ]

    def __init__(
        self,
        count=2,
        rows=1,
        layouts=None,
        active=0,
        desktops=None,
        pointers=None,
        blur=True,
        night_light=None,
        power_profile="balanced",
        profile_choices=None,
        power_state="AC",
    ):
        if desktops is not None:
            self.desktops = [tuple(item) for item in desktops]
        else:
            self.desktops = [
                (index, f"uuid-{index}", f"Desktop {index + 1}")
                for index in range(count)
            ]
        self.rows = rows
        self.layouts = list(layouts or [("us", "", "English (US)"), ("br", "", "Portuguese (BR)")])
        self.active = active
        self.calls = []
        self.fail = False
        self._next_id = len(self.desktops)
        if pointers is None:
            pointers = [
                {"sysName": f"event{index + 3}", **device}
                for index, device in enumerate(self.DEFAULT_POINTERS)
            ]
        self.pointers = {device["sysName"]: dict(device) for device in pointers}
        self.blur = blur
        self.night_light = {
            "available": True,
            "enabled": False,
            "running": False,
            "currentTemperature": 6500,
            "targetTemperature": 6500,
            "mode": 1,
        }
        self.night_light.update(night_light or {})
        self.power_profile = power_profile
        self.profile_choices = list(
            profile_choices
            if profile_choices is not None
            else ["power-saver", "balanced", "performance"]
        )
        self.power_state = power_state

    def uint(self, value):
        return int(value)

    def get_property(self, service, path, interface, name):
        self.calls.append(("get", path, name))
        if self.fail:
            raise RuntimeError("no bus")
        if path.startswith("/org/kde/KWin/InputDevice/"):
            sys_name = path.rsplit("/", 1)[-1]
            device = self.pointers.get(sys_name)
            if device is None:
                raise KeyError(path)
            if name == "sysName":
                return sys_name
            if name not in device:
                raise KeyError(name)
            return device[name]
        if path == "/org/kde/KWin/NightLight":
            if name not in self.night_light:
                raise KeyError(name)
            return self.night_light[name]
        if path == "/org/kde/Solid/PowerManagement/Actions/PowerProfile":
            if name == "currentProfile":
                return self.power_profile
            if name == "profileChoices":
                return list(self.profile_choices)
            raise KeyError(name)
        if path == "/org/kde/Solid/PowerManagement":
            if name == "currentProfile":
                return self.power_state
            raise KeyError(name)
        if name == "count":
            return len(self.desktops)
        if name == "rows":
            return self.rows
        if name == "desktops":
            return list(self.desktops)
        raise KeyError(name)

    def set_property(self, service, path, interface, name, value):
        self.calls.append(("set", path, name, value))
        if name == "rows":
            self.rows = int(value)
        if path.startswith("/org/kde/KWin/InputDevice/"):
            sys_name = path.rsplit("/", 1)[-1]
            device = self.pointers.get(sys_name)
            if device is None:
                raise KeyError(path)
            device[name] = value

    def call(self, service, path, interface, method, *args):
        self.calls.append(("call", method, *args))
        if self.fail:
            raise RuntimeError("no bus")
        if method == "ListPointers":
            return list(self.pointers.keys())
        if method == "isEffectLoaded":
            return self.blur
        if method == "loadEffect":
            self.blur = True
            return True
        if method == "unloadEffect":
            self.blur = False
            return None
        if method == "getLayoutsList":
            return self.layouts
        if method == "getLayout":
            return self.active
        if method == "setLayout":
            self.active = int(args[0])
            return None
        if method == "createDesktop":
            position, name = int(args[0]), str(args[1])
            desktop_id = f"uuid-{self._next_id}"
            self._next_id += 1
            self.desktops.append((position, desktop_id, name))
            return None
        if method == "removeDesktop":
            desktop_id = args[0]
            if not isinstance(desktop_id, str) or desktop_id.startswith("/"):
                raise TypeError(f"removeDesktop expects desktop id string, got {desktop_id!r}")
            for index, item in enumerate(self.desktops):
                if item[1] == desktop_id:
                    self.desktops.pop(index)
                    return None
            raise KeyError(desktop_id)
        if method == "reconfigure":
            return None
        if method == "setProfile":
            profile = str(args[0])
            if profile not in self.profile_choices:
                raise KeyError(profile)
            self.power_profile = profile
            return None
        if method == "reparseConfiguration":
            return None
        if method == "refreshStatus":
            return None
        if method == "configure":
            return None
        raise KeyError(method)

    def notify_config_changed(self, resource, group, keys):
        self.calls.append(("notify", resource, group, list(keys)))


class HelperTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.config = self.home / "config"
        self.config.mkdir()
        patcher = mock.patch.dict(
            os.environ,
            {
                "XDG_CONFIG_HOME": str(self.config),
                "HOME": str(self.home),
                "XDG_RUNTIME_DIR": str(self.home / "runtime"),
            },
        )
        patcher.start()
        self.addCleanup(patcher.stop)

        self.helper = load_helper()
        self.dbus = FakeDbus()
        self.helper.get_dbus = lambda: self.dbus

        self.commands = []

        def fake_run(argv, timeout=None, env=None):
            self.commands.append(list(argv))
            if "--list-themes" in argv:
                return SimpleNamespace(
                    returncode=0,
                    stdout=(
                        "You have the following cursor themes:\n"
                        " * Breeze Dark [breeze_cursors] (current)\n"
                        " * WhiteSur Cursors [WhiteSur-cursors]\n"
                    ),
                    stderr="",
                )
            return SimpleNamespace(returncode=0, stdout="", stderr="")

        self.helper.run_command = fake_run
        self.original_which = self.helper.shutil.which
        self.helper.shutil.which = lambda name: "/mock/bin/" + name
        self.addCleanup(setattr, self.helper.shutil, "which", self.original_which)

    def write_config(self, name: str, text: str) -> Path:
        path = self.config / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_read_never_writes_config(self):
        kwinrc = self.write_config("kwinrc", "[Desktops]\nNumber=2\nRows=1\n")
        inputrc = self.write_config(
            "kcminputrc",
            "[Keyboard]\nRepeatDelay=600\nRepeatRate=25\nKeep=1\n[Mouse]\ncursorTheme=Breeze\n",
        )
        before = {path: path.read_bytes() for path in (kwinrc, inputrc)}

        state = self.helper.read_state(self.dbus)

        self.assertEqual(before, {path: path.read_bytes() for path in (kwinrc, inputrc)})
        self.assertEqual(state["desktops"]["count"], 2)
        self.assertEqual(state["keyboard"]["repeatDelay"], 600)

    def test_read_desktops_from_dbus(self):
        self.dbus = FakeDbus(
            desktops=[
                (0, "2f025b87-87af-4a52-ac4a-c25c0fa69f72", "Work"),
                (1, "67bcd7f2-9540-4c3c-9962-38fd81e142a1", "Play"),
            ]
        )
        state = self.helper.read_desktops(self.dbus)

        self.assertEqual(state, {
            "count": 2,
            "rows": 1,
            "desktops": ["Work", "Play"],
            "source": "dbus",
        })

    def test_read_desktops_handles_dict_entries_gracefully(self):
        class DictDbus(FakeDbus):
            def get_property(self, service, path, interface, name):
                if name == "desktops":
                    return [
                        {"position": 1, "id": "id-b", "name": "Code"},
                        {"position": 0, "id": "id-a", "name": "Mail"},
                    ]
                return super().get_property(service, path, interface, name)

        state = self.helper.read_desktops(DictDbus(count=2))
        self.assertEqual(state["desktops"], ["Mail", "Code"])

    def test_read_desktops_falls_back_to_kwinrc(self):
        self.write_config(
            "kwinrc",
            "[Desktops]\nNumberOfDesktops=4\nRows=3\nName_1=Alpha\n",
        )
        self.dbus.fail = True

        state = self.helper.read_desktops(self.dbus)

        self.assertEqual(state["count"], 4)
        self.assertEqual(state["rows"], 3)
        self.assertEqual(state["desktops"][0], "Alpha")
        self.assertEqual(state["source"], "kwinrc")

    def test_apply_desktops_creates_removes_and_clamps_rows(self):
        self.dbus = FakeDbus(
            desktops=[
                (0, "id-alpha", "Alpha"),
                (1, "id-beta", "Beta"),
            ]
        )
        state = self.helper.apply_desktops(4, 9, self.dbus)

        self.assertEqual(state["count"], 4)
        self.assertEqual(state["rows"], 4)
        self.assertEqual(state["desktops"][:2], ["Alpha", "Beta"])
        self.assertEqual(
            [call for call in self.dbus.calls if call[0] == "call" and call[1] == "createDesktop"],
            [("call", "createDesktop", 2, "Desktop 3"), ("call", "createDesktop", 3, "Desktop 4")],
        )

        state = self.helper.apply_desktops(1, 1, self.dbus)

        self.assertEqual(state["count"], 1)
        self.assertEqual(state["desktops"], ["Alpha"])
        self.assertEqual(len(self.dbus.desktops), 1)
        remove_calls = [call for call in self.dbus.calls if call[0] == "call" and call[1] == "removeDesktop"]
        self.assertEqual(len(remove_calls), 3)
        self.assertEqual(remove_calls[-1], ("call", "removeDesktop", "id-beta"))

    def test_keyboard_write_preserves_unrelated_keys(self):
        path = self.write_config(
            "kcminputrc",
            "[Keyboard]\n# keep this comment\nRepeatDelay=600\nRepeatRate=25\nCustomKey=keep\n"
            "[Mouse]\ncursorTheme=Breeze\ncursorSize=24\n",
        )

        self.helper.apply_keyboard(350, 40, 1, dbus=self.dbus)

        text = path.read_text(encoding="utf-8")
        self.assertIn("RepeatDelay=350", text)
        self.assertIn("RepeatRate=40", text)
        self.assertIn("NumLock=1", text)
        self.assertIn("# keep this comment", text)
        self.assertIn("CustomKey=keep", text)
        self.assertIn("[Mouse]\ncursorTheme=Breeze\ncursorSize=24", text)

    def test_keyboard_apply_emits_kconfig_notify_and_reconfigure(self):
        self.helper.apply_keyboard(350, 40, 1, dbus=self.dbus)

        self.assertIn(
            ("notify", "kcminputrc", "Keyboard", ["RepeatDelay", "RepeatRate", "NumLock"]),
            self.dbus.calls,
        )
        self.assertIn(("call", "reconfigure"), self.dbus.calls)

    def test_write_config_values_preserves_crlf_and_is_atomic(self):
        path = self.config / "kcminputrc"
        original = (
            b"[Keyboard]\r\n"
            b"# untouched CRLF comment\r\n"
            b"RepeatDelay=600\r\n"
            b"Custom=keep\r\n"
        )
        path.write_bytes(original)

        with mock.patch.object(self.helper.fcntl, "flock", wraps=self.helper.fcntl.flock) as flock_mock:
            self.helper.write_config_values(
                path,
                [("Keyboard", "RepeatDelay", "350"), ("Keyboard", "RepeatRate", "40")],
            )

        raw = path.read_bytes()
        self.assertEqual(
            raw,
            b"[Keyboard]\r\n"
            b"# untouched CRLF comment\r\n"
            b"RepeatDelay=350\r\n"
            b"Custom=keep\r\n"
            b"RepeatRate=40\r\n",
        )
        self.assertGreaterEqual(flock_mock.call_count, 2)
        self.assertFalse([p for p in self.config.iterdir() if p.name.endswith(".tmp")])

    def test_write_config_values_cleans_up_temp_on_replace_failure(self):
        path = self.config / "kcminputrc"
        original = b"[Keyboard]\nRepeatDelay=600\n"
        path.write_bytes(original)

        with mock.patch.object(self.helper.os, "replace", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                self.helper.write_config_values(path, [("Keyboard", "RepeatDelay", "350")])

        self.assertEqual(path.read_bytes(), original)
        self.assertFalse([p for p in self.config.iterdir() if p.name.endswith(".tmp")])

    def test_keyboard_layout_is_validated_before_writing(self):
        path = self.write_config("kcminputrc", "[Keyboard]\nRepeatDelay=600\n")
        before = path.read_bytes()

        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_keyboard(layout=5, dbus=self.dbus)

        self.assertEqual(before, path.read_bytes())
        self.assertEqual(self.dbus.active, 0)

        self.helper.apply_keyboard(layout=1, dbus=self.dbus)
        self.assertEqual(self.dbus.active, 1)

    def test_invalid_values_are_rejected(self):
        cases = [
            lambda: self.helper.validate_desktops(0, 1),
            lambda: self.helper.validate_desktops(1, 0),
            lambda: self.helper.validate_desktops(33, 1),
            lambda: self.helper.validate_keyboard(99, None, None),
            lambda: self.helper.validate_keyboard(None, 101, None),
            lambda: self.helper.validate_keyboard(None, None, 3),
            lambda: self.helper.validate_cursor("breeze_cursors", 15),
            lambda: self.helper.validate_cursor("breeze_cursors", 97),
            lambda: self.helper.validate_cursor("bad/theme", 24),
        ]
        for case in cases:
            with self.assertRaises(self.helper.SettingsError):
                case()

    def test_cursor_apply_uses_allowlisted_argv(self):
        state = self.helper.apply_cursor("breeze_cursors", 32)

        self.assertIn(["--size", "32", "breeze_cursors"], [command[1:] for command in self.commands])
        self.assertEqual(state["size"], 32)
        text = (self.config / "kcminputrc").read_text(encoding="utf-8")
        self.assertIn("cursorTheme=breeze_cursors", text)
        self.assertIn("cursorSize=32", text)
        self.assertIn(
            ("notify", "kcminputrc", "Mouse", ["cursorTheme", "cursorSize"]),
            self.dbus.calls,
        )
        self.assertIn(("call", "reconfigure"), self.dbus.calls)

    def test_cursor_size_validated_against_xcursor_theme_sizes(self):
        data_dir = self.home / "data"
        cursors_dir = data_dir / "icons" / "FixedTheme" / "cursors"
        cursors_dir.mkdir(parents=True)
        # Build a minimal valid Xcursor binary advertising only sizes 24 and 48.
        header = struct.pack("<4sIII", b"Xcur", 16, 0x10000, 2)
        toc = struct.pack("<III", 0xFFFD0002, 24, 40) + struct.pack("<III", 0xFFFD0002, 48, 40)
        (cursors_dir / "left_ptr").write_bytes(header + toc)

        with mock.patch.dict(
            os.environ,
            {"XDG_DATA_HOME": str(data_dir), "XDG_DATA_DIRS": str(data_dir)},
        ):
            original_run = self.helper.run_command

            def fixed_run(argv, **kwargs):
                if "--list-themes" in argv:
                    return SimpleNamespace(
                        returncode=0,
                        stdout=" * Fixed Theme [FixedTheme]\n",
                        stderr="",
                    )
                return original_run(argv)

            self.helper.run_command = fixed_run
            with self.assertRaises(self.helper.SettingsError):
                self.helper.apply_cursor("FixedTheme", 32)

            state = self.helper.apply_cursor("FixedTheme", 48)
            self.assertEqual(state["size"], 48)

    def test_cursor_same_theme_size_change_persists_and_notifies(self):
        self.write_config("kcminputrc", "[Mouse]\ncursorTheme=breeze_cursors\ncursorSize=24\n")
        state = self.helper.apply_cursor("breeze_cursors", 48, dbus=self.dbus)

        self.assertEqual(state["theme"], "breeze_cursors")
        self.assertEqual(state["size"], 48)
        text = (self.config / "kcminputrc").read_text(encoding="utf-8")
        self.assertIn("cursorTheme=breeze_cursors", text)
        self.assertIn("cursorSize=48", text)
        self.assertIn(
            ("notify", "kcminputrc", "Mouse", ["cursorTheme", "cursorSize"]),
            self.dbus.calls,
        )
        self.assertIn(("call", "reconfigure"), self.dbus.calls)

    def test_cursor_rejects_unknown_theme_without_running_it(self):
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_cursor("not-installed", 32)

        self.assertFalse(any("--size" in command for command in self.commands))

    def test_cursor_theme_list_parses_localized_output(self):
        themes = self.helper._parse_cursor_themes(
            "Você tem os seguintes temas de ponteiro no seu sistema:\n"
            " * WhiteSur Cursors [WhiteSur-cursors]\n"
            " * Breeze Dark [breeze_cursors] (Tema atual para esta sessão do Plasma)\n"
        )

        self.assertEqual(themes, [
            {"name": "WhiteSur-cursors", "displayName": "WhiteSur Cursors"},
            {"name": "breeze_cursors", "displayName": "Breeze Dark"},
        ])

    # -- pointer devices ----------------------------------------------------

    def test_read_pointer_filters_virtual_devices_when_physical_exist(self):
        state = self.helper.read_pointer(self.dbus)

        self.assertEqual(state["source"], "dbus")
        self.assertEqual([device["sysName"] for device in state["devices"]], ["event3", "event4"])
        mouse, touchpad = state["devices"]
        self.assertNotIn("tapToClick", mouse)
        self.assertTrue(touchpad["touchpad"])
        self.assertIn("tapToClick", touchpad)
        self.assertIn("disableWhileTyping", touchpad)

    def test_read_pointer_keeps_virtual_devices_when_none_are_physical(self):
        dbus = FakeDbus(pointers=[
            {
                "sysName": "event9",
                "name": "Virtual Mouse",
                "vendor": 0,
                "product": 0,
                "touchpad": False,
                "pointerAcceleration": 0.0,
                "pointerAccelerationProfileFlat": False,
                "naturalScroll": False,
                "leftHanded": False,
                "isVirtual": True,
            }
        ])

        state = self.helper.read_pointer(dbus)

        self.assertEqual([device["sysName"] for device in state["devices"]], ["event9"])

    def test_read_pointer_accepts_object_paths_from_list_pointers(self):
        class PathDbus(FakeDbus):
            def call(self, service, path, interface, method, *args):
                if method == "ListPointers":
                    return ["/org/kde/KWin/InputDevice/event3"]
                return super().call(service, path, interface, method, *args)

        state = self.helper.read_pointer(PathDbus())

        self.assertEqual([device["sysName"] for device in state["devices"]], ["event3"])

    def test_read_pointer_reports_unavailable_without_a_bus(self):
        self.dbus.fail = True

        state = self.helper.read_pointer(self.dbus)

        self.assertEqual(state, {"devices": [], "source": "unavailable"})

    def test_apply_pointer_rejects_devices_outside_the_live_list(self):
        for bad in ("event99", "../event3", "/org/kde/KWin/InputDevice/event3", "event3/"):
            with self.subTest(device=bad):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_pointer(bad, accel=0.1, dbus=self.dbus)

        self.assertFalse([call for call in self.dbus.calls if call[0] == "set"])

    def test_apply_pointer_validates_acceleration_range_and_finiteness(self):
        for bad in (-1.5, 1.5, float("nan"), float("inf")):
            with self.subTest(accel=bad):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_pointer("event3", accel=bad, dbus=self.dbus)

        self.helper.apply_pointer("event3", accel=-1.0, dbus=self.dbus)
        self.helper.apply_pointer("event3", accel=1.0, dbus=self.dbus)

    def test_apply_pointer_rejects_touchpad_options_on_a_mouse(self):
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_pointer("event3", tap_to_click=True, dbus=self.dbus)
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_pointer("event3", disable_while_typing=True, dbus=self.dbus)

    def test_apply_pointer_applies_live_and_persists_libinput_group(self):
        self.write_config(
            "kcminputrc",
            "[Libinput][1739][52833][Synaptics Touchpad]\nPointerAcceleration=0.2\nCustom=keep\n",
        )

        state = self.helper.apply_pointer(
            "event4",
            accel=0.35,
            flat=False,
            natural_scroll=False,
            left_handed=True,
            tap_to_click=True,
            disable_while_typing=False,
            dbus=self.dbus,
        )

        text = (self.config / "kcminputrc").read_text(encoding="utf-8")
        self.assertIn("[Libinput][1739][52833][Synaptics Touchpad]", text)
        self.assertIn("PointerAcceleration=0.35", text)
        self.assertIn("PointerAccelerationProfile=2", text)
        self.assertIn("NaturalScroll=false", text)
        self.assertIn("LeftHanded=true", text)
        self.assertIn("TapToClick=true", text)
        self.assertIn("DisableWhileTyping=false", text)
        self.assertIn("Custom=keep", text)
        self.assertIn(
            ("set", "/org/kde/KWin/InputDevice/event4", "pointerAcceleration", 0.35),
            self.dbus.calls,
        )
        self.assertIn(
            ("set", "/org/kde/KWin/InputDevice/event4", "pointerAccelerationProfileFlat", False),
            self.dbus.calls,
        )
        self.assertIn(
            ("notify", "kcminputrc", "Libinput][1739][52833][Synaptics Touchpad",
             ["PointerAcceleration", "PointerAccelerationProfile", "NaturalScroll",
              "LeftHanded", "TapToClick", "DisableWhileTyping"]),
            self.dbus.calls,
        )
        touchpad = next(device for device in state["devices"] if device["sysName"] == "event4")
        self.assertEqual(touchpad["pointerAcceleration"], 0.35)
        self.assertFalse(touchpad["pointerAccelerationProfileFlat"])
        self.assertTrue(touchpad["leftHanded"])

    def test_apply_pointer_flat_profile_persists_value_one(self):
        self.helper.apply_pointer("event4", flat=True, dbus=self.dbus)

        text = (self.config / "kcminputrc").read_text(encoding="utf-8")
        self.assertIn("PointerAccelerationProfile=1", text)

    # -- effects ------------------------------------------------------------

    def test_read_effects_prefers_live_blur_state(self):
        self.write_config("kwinrc", "[Plugins]\nblurEnabled=false\n")
        self.dbus.blur = True

        state = self.helper.read_effects(self.dbus)

        self.assertTrue(state["blurEnabled"])

    def test_read_effects_falls_back_to_config_and_defaults(self):
        self.write_config(
            "kwinrc",
            "[Plugins]\nblurEnabled=false\n[org.kde.kdecoration2]\nBorderSize=Large\n",
        )
        self.write_config("kdeglobals", "[KDE]\nAnimationDurationFactor=1.5\n")
        self.dbus.fail = True

        self.assertEqual(
            self.helper.read_effects(self.dbus),
            {"blurEnabled": False, "animationSpeed": 1.5, "borderSize": "Large", "borderSizeAuto": True},
        )

        (self.config / "kwinrc").unlink()
        (self.config / "kdeglobals").unlink()
        self.assertEqual(
            self.helper.read_effects(self.dbus),
            {"blurEnabled": True, "animationSpeed": 1.0, "borderSize": "Normal", "borderSizeAuto": True},
        )

    def test_read_effects_ignores_unknown_border_size(self):
        self.write_config("kwinrc", "[org.kde.kdecoration2]\nBorderSize=Enormous\n")

        state = self.helper.read_effects(self.dbus)

        self.assertEqual(state["borderSize"], "Normal")

    def test_apply_effects_validates_values(self):
        for speed in (-0.5, 4.5, float("nan"), float("inf")):
            with self.subTest(speed=speed):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_effects(animation_speed=speed)
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_effects(border_size="Enormous")
        self.assertFalse((self.config / "kwinrc").exists())
        self.assertFalse((self.config / "kdeglobals").exists())

    def test_apply_effects_writes_both_files_and_applies_live(self):
        self.write_config(
            "kwinrc",
            "[Plugins]\nblurEnabled=true\nend4-pc-bridgeEnabled=true\n"
            "[org.kde.kdecoration2]\nBorderSize=Normal\nButtonsOnLeft=M\n",
        )
        self.write_config(
            "kdeglobals",
            "[KDE]\nLookAndFeelPackage=org.kde.breezedark.desktop\n"
            "[General]\nColorScheme=BreezeDark\n",
        )

        state = self.helper.apply_effects(
            blur=False, animation_speed=2.0, border_size="Large", dbus=self.dbus
        )

        kwinrc = (self.config / "kwinrc").read_text(encoding="utf-8")
        self.assertIn("blurEnabled=false", kwinrc)
        self.assertIn("BorderSizeAuto=false", kwinrc)
        self.assertIn("BorderSize=Large", kwinrc)
        self.assertIn("end4-pc-bridgeEnabled=true", kwinrc)
        self.assertIn("ButtonsOnLeft=M", kwinrc)
        kdeglobals = (self.config / "kdeglobals").read_text(encoding="utf-8")
        self.assertIn("AnimationDurationFactor=2", kdeglobals)
        self.assertIn("LookAndFeelPackage=org.kde.breezedark.desktop", kdeglobals)
        self.assertIn("ColorScheme=BreezeDark", kdeglobals)
        self.assertIn(("call", "unloadEffect", "blur"), self.dbus.calls)
        self.assertIn(("call", "reconfigure"), self.dbus.calls)
        self.assertIn(
            ("notify", "kwinrc", "Plugins", ["blurEnabled"]), self.dbus.calls
        )
        self.assertIn(
            ("notify", "kwinrc", "org.kde.kdecoration2", ["BorderSizeAuto", "BorderSize"]),
            self.dbus.calls,
        )
        self.assertIn(
            ("notify", "kdeglobals", "KDE", ["AnimationDurationFactor"]),
            self.dbus.calls,
        )
        self.assertFalse(state["blurEnabled"])
        self.assertEqual(state["borderSize"], "Large")
        self.assertFalse(state["borderSizeAuto"])
        self.assertEqual(state["animationSpeed"], 2.0)

    def test_apply_effects_reports_live_blur_load_failure(self):
        class FailingBlurDbus:
            def __init__(self):
                self.calls = []

            def call(self, service, path, iface, method, *args):
                self.calls.append((method, *args))
                if method == "loadEffect":
                    return False
                return None

            def notify_config_changed(self, resource, group, keys):
                self.calls.append(("notify", resource, group, list(keys)))

        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_effects(blur=True, dbus=FailingBlurDbus())
        self.assertIn("blurEnabled=true", (self.config / "kwinrc").read_text(encoding="utf-8"))

    def test_pointer_escapes_kconfig_group_segment_and_falls_back_to_devices_sys_names(self):
        class LegacyDbus:
            def call(self, service, path, iface, method, *args):
                if method == "ListPointers":
                    raise RuntimeError("UnknownMethod")
                return None

            def get_property(self, service, path, iface, prop):
                if prop == "devicesSysNames":
                    return ["event1", "event2", "event9"]
                if path.endswith("/event2") and prop == "pointer":
                    return True
                if path.endswith("/event2") and prop == "name":
                    return "Mouse [Pro]\\v2\nExtra"
                return False

        names = self.helper.list_pointer_sys_names(LegacyDbus())
        self.assertEqual(names, ["event2"])
        group = self.helper._pointer_config_group({
            "vendor": 1, "product": 2, "name": "Mouse [Pro]\\v2\nExtra",
        })
        self.assertNotIn("\n", group)
        self.assertIn("\\x5bPro\\x5d", group)
        self.assertIn("\\\\v2\\nExtra", group)

    def test_apply_effects_enabling_blur_loads_the_effect(self):
        self.dbus.blur = False

        self.helper.apply_effects(blur=True, dbus=self.dbus)

        self.assertIn(("call", "loadEffect", "blur"), self.dbus.calls)
        self.assertTrue((self.config / "kwinrc").read_text(encoding="utf-8").count("blurEnabled=true") == 1)

    # -- night light --------------------------------------------------------

    def test_read_night_light_defaults(self):
        state = self.helper.read_night_light(self.dbus)

        self.assertEqual(state, {
            "available": True,
            "active": False,
            "mode": "DarkLight",
            "nightTemperature": 4500,
            "dayTemperature": 6500,
            "running": False,
            "currentTemperature": 6500,
        })

    def test_read_night_light_reads_kwinrc_and_live_state(self):
        self.write_config(
            "kwinrc",
            "[NightColor]\nActive=true\nMode=DarkLight\nNightTemperature=3000\nDayTemperature=5500\n",
        )
        self.dbus.night_light.update({
            "running": True,
            "currentTemperature": 3012,
            "available": True,
        })

        state = self.helper.read_night_light(self.dbus)

        self.assertTrue(state["active"])
        self.assertEqual(state["mode"], "DarkLight")
        self.assertEqual(state["nightTemperature"], 3000)
        self.assertEqual(state["dayTemperature"], 5500)
        self.assertTrue(state["running"])
        self.assertEqual(state["currentTemperature"], 3012)

    def test_read_night_light_clamps_out_of_range_config(self):
        self.write_config(
            "kwinrc",
            "[NightColor]\nNightTemperature=500\nDayTemperature=9000\nMode=Sunset\n",
        )

        state = self.helper.read_night_light(self.dbus)

        self.assertEqual(state["nightTemperature"], 1000)
        self.assertEqual(state["dayTemperature"], 6500)
        self.assertEqual(state["mode"], "DarkLight")

    def test_apply_night_light_validates_values(self):
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_night_light(mode="Sunset")
        for temperature in (999, 6501, -1):
            with self.subTest(temperature=temperature):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_night_light(night_temperature=temperature)
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_night_light(day_temperature=temperature)
        self.assertFalse((self.config / "kwinrc").exists())

    def test_apply_night_light_persists_and_reconfigures(self):
        self.write_config(
            "kwinrc",
            "[NightColor]\nNightTemperature=4500\n[Desktops]\nNumber=2\n",
        )

        state = self.helper.apply_night_light(
            active=True,
            mode="Constant",
            night_temperature=3200,
            day_temperature=6000,
            dbus=self.dbus,
        )

        text = (self.config / "kwinrc").read_text(encoding="utf-8")
        self.assertIn("[NightColor]", text)
        self.assertIn("Active=true", text)
        self.assertIn("Mode=Constant", text)
        self.assertIn("NightTemperature=3200", text)
        self.assertIn("DayTemperature=6000", text)
        self.assertIn("[Desktops]\nNumber=2", text.split("[NightColor]")[1])
        self.assertIn(
            ("notify", "kwinrc", "NightColor",
             ["Active", "Mode", "NightTemperature", "DayTemperature"]),
            self.dbus.calls,
        )
        self.assertIn(("call", "reconfigure"), self.dbus.calls)
        self.assertTrue(state["active"])
        self.assertEqual(state["mode"], "Constant")
        self.assertEqual(state["nightTemperature"], 3200)
        self.assertEqual(state["dayTemperature"], 6000)

    # -- idle lock ----------------------------------------------------------

    def test_read_idle_lock_defaults(self):
        self.assertEqual(
            self.helper.read_idle_lock(self.dbus),
            {"autolock": True, "lockOnResume": True, "timeoutMinutes": 5},
        )

    def test_read_idle_lock_reads_and_clamps_config(self):
        self.write_config(
            "kscreenlockerrc",
            "[Daemon]\nAutolock=false\nLockOnResume=false\nTimeout=200\n",
        )

        state = self.helper.read_idle_lock(self.dbus)

        self.assertEqual(state, {"autolock": False, "lockOnResume": False, "timeoutMinutes": 120})

        self.write_config("kscreenlockerrc", "[Daemon]\nTimeout=-4\n")
        self.assertEqual(self.helper.read_idle_lock(self.dbus)["timeoutMinutes"], 0)

    def test_apply_idle_lock_validates_values(self):
        for timeout in (-1, 121):
            with self.subTest(timeout=timeout):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_idle_lock(timeout_minutes=timeout, dbus=self.dbus)
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_idle_lock(autolock=1, dbus=self.dbus)
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_idle_lock(lock_on_resume="false", dbus=self.dbus)
        self.assertFalse((self.config / "kscreenlockerrc").exists())

    def test_apply_idle_lock_persists_notifies_and_reconfigures(self):
        self.write_config(
            "kscreenlockerrc",
            "[Daemon]\nAutolock=true\nLockOnResume=true\nTimeout=5\n"
            "[General]\nKeep=1\n",
        )

        state = self.helper.apply_idle_lock(
            autolock=False, lock_on_resume=False, timeout_minutes=10, dbus=self.dbus
        )

        text = (self.config / "kscreenlockerrc").read_text(encoding="utf-8")
        self.assertIn("Autolock=false", text)
        self.assertIn("LockOnResume=false", text)
        self.assertIn("Timeout=10", text)
        self.assertIn("[General]\nKeep=1", text)
        self.assertIn(
            ("notify", "kscreenlockerrc", "Daemon", ["Autolock", "LockOnResume", "Timeout"]),
            self.dbus.calls,
        )
        self.assertIn(("call", "configure"), self.dbus.calls)
        self.assertEqual(state, {"autolock": False, "lockOnResume": False, "timeoutMinutes": 10})

    # -- power --------------------------------------------------------------

    def test_read_power_defaults_when_dbus_is_unavailable(self):
        self.dbus.fail = True

        state = self.helper.read_power(self.dbus)

        self.assertEqual(state, {
            "currentProfile": "",
            "profileChoices": [],
            "powerState": "AC",
            "acSuspendMinutes": 15,
            "acSuspendAction": 0,
        })

    def test_read_power_falls_back_when_the_bus_cannot_connect(self):
        with mock.patch.object(self.helper, "get_dbus", side_effect=self.helper.SettingsError("no bus")):
            state = self.helper.read_power()

        self.assertEqual(state["profileChoices"], [])
        self.assertEqual(state["powerState"], "AC")

    def test_read_power_reads_live_profile_and_config(self):
        self.write_config(
            "powerdevilrc",
            "[AC][SuspendSession]\nidleTime=900000\nsessionManagement=0\n"
            "[AC][SuspendAndShutdown]\nAutoSuspendAction=2\n",
        )
        self.dbus.power_profile = "performance"
        self.dbus.power_state = "Battery"

        state = self.helper.read_power(self.dbus)

        self.assertEqual(state["currentProfile"], "performance")
        self.assertEqual(state["profileChoices"], ["power-saver", "balanced", "performance"])
        self.assertEqual(state["powerState"], "Battery")
        self.assertEqual(state["acSuspendMinutes"], 15)
        self.assertEqual(state["acSuspendAction"], 2)

    def test_read_power_clamps_minutes_and_rejects_unknown_action(self):
        self.write_config(
            "powerdevilrc",
            "[AC][SuspendSession]\nidleTime=99999999\n"
            "[AC][SuspendAndShutdown]\nAutoSuspendAction=3\n",
        )

        state = self.helper.read_power(self.dbus)

        self.assertEqual(state["acSuspendMinutes"], 240)
        self.assertEqual(state["acSuspendAction"], 0)

    def test_apply_power_validates_values(self):
        for minutes in (-1, 241):
            with self.subTest(minutes=minutes):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_power(ac_suspend_minutes=minutes, dbus=self.dbus)
        for action in (-1, 3, 4, 9):
            with self.subTest(action=action):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_power(ac_suspend_action=action, dbus=self.dbus)
        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_power(profile="turbo", dbus=self.dbus)
        self.assertFalse((self.config / "powerdevilrc").exists())

    def test_apply_power_rejects_profile_without_live_choices(self):
        empty = FakeDbus(profile_choices=[])

        with self.assertRaises(self.helper.SettingsError):
            self.helper.apply_power(profile="balanced", dbus=empty)
        self.assertFalse((self.config / "powerdevilrc").exists())

    def test_apply_power_writes_seconds_notifies_and_refreshes(self):
        self.write_config(
            "powerdevilrc",
            "[AC][SuspendAndShutdown]\nAutoSuspendAction=0\nAutoSuspendIdleTimeoutSec=0\n"
            "[Battery][SuspendSession]\nidleTime=300000\n",
        )

        state = self.helper.apply_power(
            ac_suspend_minutes=15, ac_suspend_action=8, dbus=self.dbus
        )

        text = (self.config / "powerdevilrc").read_text(encoding="utf-8")
        self.assertIn("AutoSuspendIdleTimeoutSec=900", text)
        self.assertIn("AutoSuspendAction=8", text)
        self.assertIn("[Battery][SuspendSession]\nidleTime=300000", text)
        self.assertIn(
            ("notify", "powerdevilrc", "AC][SuspendAndShutdown", ["AutoSuspendIdleTimeoutSec", "AutoSuspendAction"]),
            self.dbus.calls,
        )
        self.assertIn(("call", "reparseConfiguration"), self.dbus.calls)
        self.assertIn(("call", "refreshStatus"), self.dbus.calls)
        self.assertEqual(state["acSuspendMinutes"], 15)
        self.assertEqual(state["acSuspendAction"], 8)

    def test_read_idle_lock_preserves_fractional_timeout(self):
        self.write_config("kscreenlockerrc", "[Daemon]\nTimeout=0.5\n")
        state = self.helper.read_idle_lock(self.dbus)
        self.assertEqual(state["timeoutMinutes"], 0.5)

    def test_read_displays_handles_disabled_output_and_missing_brightness(self):
        payload = {
            "outputs": [
                {
                    "name": "HDMI-A-2",
                    "enabled": False,
                    "connected": True,
                    "currentModeId": "",
                    "scale": 1.0,
                    "modes": [{"id": "1", "size": {"width": 1920, "height": 1080}, "refreshRate": 60}],
                },
            ]
        }
        self.helper.run_command = lambda argv, timeout=None: SimpleNamespace(
            returncode=0, stdout=json.dumps(payload), stderr=""
        )
        state = self.helper.read_displays()
        self.assertEqual(state["outputs"][0]["width"], 0)
        self.assertEqual(state["outputs"][0]["height"], 0)
        self.assertIsNone(state["outputs"][0]["brightness"])

    def test_apply_power_sets_the_live_profile(self):
        state = self.helper.apply_power(profile="performance", dbus=self.dbus)

        self.assertIn(("call", "setProfile", "performance"), self.dbus.calls)
        self.assertEqual(state["currentProfile"], "performance")

    def test_apply_display_rejects_invalid_targets_before_touching_kscreen(self):
        payload = {
            "outputs": [
                {
                    "id": 7,
                    "name": "DP-1",
                    "enabled": True,
                    "connected": True,
                    "currentModeId": "m2",
                    "scale": 1.0,
                    "pos": {"x": 0, "y": 0},
                    "modes": [{"id": "m2", "size": {"width": 1920, "height": 1080}, "refreshRate": 60}],
                }
            ]
        }
        calls = []

        def fake_run(argv, timeout=None):
            calls.append(list(argv))
            return SimpleNamespace(returncode=0, stdout=json.dumps(payload), stderr="")

        self.helper.run_command = fake_run
        invalid = (
            {"output_id": 99, "mode_id": "m2", "scale": 1.0},
            {"output_id": 7, "mode_id": "not-a-mode", "scale": 1.0},
            {"output_id": 7, "mode_id": "m2", "scale": 3.5},
            {"output_id": 7, "mode_id": "m2", "scale": float("nan")},
            {"output_id": -1, "mode_id": "m2", "scale": 1.0},
        )
        for kwargs in invalid:
            with self.subTest(kwargs=kwargs):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_display(**kwargs, rollback_seconds=15)
        self.assertTrue(all("output." not in " ".join(argv) for argv in calls))
        self.assertFalse(self.helper.rollback_state_path().exists())

    def test_apply_display_rejects_rollback_delay_outside_the_allowed_range(self):
        for seconds in (0, 61, -1):
            with self.subTest(seconds=seconds):
                with self.assertRaises(self.helper.SettingsError):
                    self.helper.apply_display(7, "m2", 1.0, rollback_seconds=seconds)
        self.assertFalse(self.helper.rollback_state_path().exists())

    # -- displays -----------------------------------------------------------

    def test_read_displays_parses_kscreen_doctor_json(self):
        payload = {
            "outputs": [
                {
                    "id": 7,
                    "name": "DP-1",
                    "enabled": True,
                    "connected": True,
                    "currentModeId": "7",
                    "scale": 1.5,
                    "brightness": 0.5,
                    "ddcCiAllowed": False,
                    "pos": {"x": -1920, "y": 0},
                    "modes": [
                        {"id": "6", "size": {"width": 1920, "height": 1080}, "refreshRate": 60},
                        {"id": "7", "size": {"width": 2560, "height": 1440}, "refreshRate": 143.856},
                        # Duplicate ids and lower resolutions must be dropped/sorted.
                        {"id": "7", "size": {"width": 1, "height": 1}, "refreshRate": 1},
                    ],
                },
                {
                    "id": 9,
                    "name": "HDMI-A-1",
                    "enabled": False,
                    "connected": False,
                    "currentModeId": "",
                    "scale": 1,
                    "brightness": 0,
                    "ddcCiAllowed": True,
                    "modes": [],
                },
            ]
        }
        seen = []

        def display_run(argv, timeout=None):
            seen.append((list(argv), timeout))
            return SimpleNamespace(returncode=0, stdout=json.dumps(payload), stderr="")

        self.helper.run_command = display_run

        state = self.helper.read_displays()

        self.assertEqual(state["source"], "kscreen-doctor")
        self.assertIsNone(state["pendingRollback"])
        self.assertEqual(state["outputs"], [
            {
                "id": 7,
                "name": "DP-1",
                "enabled": True,
                "connected": True,
                "currentModeId": "7",
                "modes": [
                    {"id": "7", "width": 2560, "height": 1440, "refreshRate": 143.856},
                    {"id": "6", "width": 1920, "height": 1080, "refreshRate": 60.0},
                ],
                "width": 2560,
                "height": 1440,
                "refreshRate": 143.856,
                "scale": 1.5,
                "x": -1920,
                "y": 0,
                "brightness": 0.5,
                "ddcCiAllowed": False,
            },
            {
                "id": 9,
                "name": "HDMI-A-1",
                "enabled": False,
                "connected": False,
                "currentModeId": "",
                "modes": [],
                "width": 0,
                "height": 0,
                "refreshRate": 0,
                "scale": 1,
                "x": 0,
                "y": 0,
                "brightness": 0,
                "ddcCiAllowed": True,
            },
        ])
        self.assertEqual(seen, [(["/mock/bin/kscreen-doctor", "-j"], 2)])

    def test_read_displays_reports_unavailable_gracefully(self):
        unavailable = {"outputs": [], "source": "unavailable", "pendingRollback": None}
        self.helper.shutil.which = lambda name: None
        self.assertEqual(self.helper.read_displays(), unavailable)

        self.helper.shutil.which = lambda name: "/mock/bin/" + name
        self.helper.run_command = lambda argv, timeout=None: SimpleNamespace(
            returncode=1, stdout="", stderr="boom"
        )
        self.assertEqual(self.helper.read_displays(), unavailable)

        self.helper.run_command = lambda argv, timeout=None: SimpleNamespace(
            returncode=0, stdout="not json", stderr=""
        )
        self.assertEqual(self.helper.read_displays(), unavailable)

        def timeout_run(argv, timeout=None):
            raise subprocess.TimeoutExpired(argv, timeout)

        self.helper.run_command = timeout_run
        self.assertEqual(self.helper.read_displays(), unavailable)

    def test_read_state_includes_the_phase_three_domains(self):
        state = self.helper.read_state(self.dbus)

        self.assertEqual(
            sorted(state.keys()),
            [
                "cursor", "desktops", "displays", "effects", "idleLock",
                "keyboard", "nightLight", "pointer", "power",
            ],
        )
        self.assertEqual(len(state["pointer"]["devices"]), 2)
        self.assertIn("blurEnabled", state["effects"])
        self.assertIn("nightTemperature", state["nightLight"])
        self.assertEqual(sorted(state["idleLock"].keys()), ["autolock", "lockOnResume", "timeoutMinutes"])
        self.assertEqual(state["power"]["powerState"], "AC")
        self.assertEqual(state["displays"], {"outputs": [], "source": "unavailable", "pendingRollback": None})


class DisplayRollbackTest(unittest.TestCase):
    """End-to-end tests for the transactional kscreen display writer."""

    OUTPUT_ID = 7
    PRIOR_MODE = "m2"
    PRIOR_SCALE = "1.25"

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.runtime = self.root / "runtime"
        self.runtime.mkdir()
        self.runtime.chmod(0o700)
        self.home = self.root / "home"
        self.home.mkdir()
        self.config = self.root / "config"
        self.config.mkdir()
        self.log = self.root / "kscreen.log"
        self.log.write_text("", encoding="utf-8")
        self.order_log = self.root / "kscreen-order.log"
        self.order_log.write_text("", encoding="utf-8")
        self.fail_marker = self.root / "fail-apply"
        self.fail_always = self.root / "fail-always"
        self.payload = self.root / "outputs.json"
        self.payload.write_text(
            json.dumps(
                {
                    "outputs": [
                        {
                            "id": self.OUTPUT_ID,
                            "name": "DP-1",
                            "enabled": True,
                            "connected": True,
                            "currentModeId": self.PRIOR_MODE,
                            "scale": float(self.PRIOR_SCALE),
                            "pos": {"x": 0, "y": 0},
                            "brightness": 0.5,
                            "ddcCiAllowed": False,
                            "modes": [
                                {"id": "m1", "size": {"width": 1920, "height": 1080}, "refreshRate": 60},
                                {"id": self.PRIOR_MODE, "size": {"width": 2560, "height": 1440}, "refreshRate": 143.856},
                            ],
                        }
                    ]
                }
            ),
            encoding="utf-8",
        )
        self.state_file = self.runtime / "end4-kde" / "display-rollback.json"
        fake = self.bin / "kscreen-doctor"
        fake.write_text(
            "#!/bin/sh\n"
            f'printf \'%s\\n\' "$*" >> "{self.log}"\n'
            'if [ "$1" = "-j" ]; then\n'
            f'  cat "{self.payload}"\n'
            "  exit 0\n"
            "fi\n"
            f'if [ -f "{self.state_file}" ]; then\n'
            f'  echo state-present >> "{self.order_log}"\n'
            "else\n"
            f'  echo state-missing >> "{self.order_log}"\n'
            "fi\n"
            f'if [ -f "{self.fail_always}" ]; then\n'
            '  echo "applying config failed!"\n'
            "  exit 0\n"
            "fi\n"
            f'if [ -f "{self.fail_marker}" ]; then\n'
            f'  rm -f "{self.fail_marker}"\n'
            '  echo "applying config failed!"\n'
            "fi\n"
            "exit 0\n",
            encoding="utf-8",
        )
        fake.chmod(0o755)
        self.env = {
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.config),
            "XDG_RUNTIME_DIR": str(self.runtime),
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "DBUS_SESSION_BUS_ADDRESS": "unix:path=/nonexistent",
            "LC_ALL": "C",
            "PYTHONPATH": "",
        }

    def run_helper(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(HELPER), *args],
            capture_output=True,
            text=True,
            env=self.env,
            timeout=30,
            check=False,
        )

    def kscreen_lines(self) -> list[str]:
        return [line for line in self.log.read_text(encoding="utf-8").splitlines() if line]

    def apply_lines(self) -> list[str]:
        return [line for line in self.kscreen_lines() if "output." in line]

    def pending_token(self) -> str:
        return json.loads(self.state_file.read_text(encoding="utf-8"))["token"]

    def write_pending_state(self, **overrides: object) -> str:
        state: dict[str, object] = {
            "token": "a" * 32,
            "outputId": self.OUTPUT_ID,
            "modeId": self.PRIOR_MODE,
            "scale": float(self.PRIOR_SCALE),
            "targetModeId": "m1",
            "targetScale": 1.0,
            "expiresAt": time.time() + 30,
        }
        state.update(overrides)
        self.state_file.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(self.state_file.parent, 0o700)
        self.state_file.write_text(json.dumps(state), encoding="utf-8")
        os.chmod(self.state_file, 0o600)
        return str(state["token"])

    def test_apply_records_prior_state_and_applies_the_validated_change(self):
        result = self.run_helper(
            "apply-display",
            "--output", str(self.OUTPUT_ID),
            "--mode", "m1",
            "--scale", "1.0",
            "--rollback-seconds", "1",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        state = json.loads(self.state_file.read_text(encoding="utf-8"))
        self.assertEqual(state["outputId"], self.OUTPUT_ID)
        self.assertEqual(state["modeId"], self.PRIOR_MODE)
        self.assertEqual(float(state["scale"]), float(self.PRIOR_SCALE))
        self.assertEqual(self.state_file.stat().st_mode & 0o777, 0o600)
        self.assertEqual(
            self.apply_lines(),
            [f"output.{self.OUTPUT_ID}.mode.m1 output.{self.OUTPUT_ID}.scale.1"],
        )
        payload = json.loads(result.stdout)
        self.assertEqual(payload["state"]["displays"]["pendingRollback"]["outputId"], self.OUTPUT_ID)

    def test_watchdog_restores_prior_mode_and_scale_after_the_delay(self):
        result = self.run_helper(
            "apply-display",
            "--output", str(self.OUTPUT_ID),
            "--mode", "m1",
            "--scale", "1.0",
            "--rollback-seconds", "1",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        token = self.pending_token()

        rolled = self.run_helper("rollback-wait", "--token", token, "--delay", "0.15")

        self.assertEqual(rolled.returncode, 0, rolled.stderr)
        self.assertTrue(json.loads(rolled.stdout)["state"]["reverted"])
        self.assertEqual(
            self.apply_lines()[-1],
            f"output.{self.OUTPUT_ID}.mode.{self.PRIOR_MODE} "
            f"output.{self.OUTPUT_ID}.scale.{self.PRIOR_SCALE}",
        )
        self.assertFalse(self.state_file.exists())

    def test_confirm_removes_pending_state_so_the_watchdog_does_not_revert(self):
        result = self.run_helper(
            "apply-display",
            "--output", str(self.OUTPUT_ID),
            "--mode", "m1",
            "--scale", "1.0",
            "--rollback-seconds", "1",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        token = self.pending_token()

        confirmed = self.run_helper("confirm-display", "--token", token)

        self.assertEqual(confirmed.returncode, 0, confirmed.stderr)
        self.assertIsNone(json.loads(confirmed.stdout)["state"]["displays"]["pendingRollback"])
        self.assertFalse(self.state_file.exists())
        # Let the detached 1 s watchdog wake up: no restore line may appear.
        import time

        time.sleep(1.4)
        self.assertEqual(len(self.apply_lines()), 1, self.apply_lines())

    def test_revert_restores_immediately_and_cancels_the_watchdog(self):
        result = self.run_helper(
            "apply-display",
            "--output", str(self.OUTPUT_ID),
            "--mode", "m1",
            "--scale", "1.0",
            "--rollback-seconds", "1",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        token = self.pending_token()

        reverted = self.run_helper("revert-display", "--token", token)

        self.assertEqual(reverted.returncode, 0, reverted.stderr)
        self.assertEqual(
            self.apply_lines()[-1],
            f"output.{self.OUTPUT_ID}.mode.{self.PRIOR_MODE} "
            f"output.{self.OUTPUT_ID}.scale.{self.PRIOR_SCALE}",
        )
        self.assertFalse(self.state_file.exists())

    def test_invalid_targets_and_mismatched_tokens_never_call_kscreen(self):
        cases = (
            ("apply-display", "--output", "99", "--mode", "m1", "--scale", "1.0"),
            ("apply-display", "--output", str(self.OUTPUT_ID), "--mode", "nope", "--scale", "1.0"),
            ("apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1", "--scale", "4.0"),
            ("apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1", "--scale", "nan"),
            ("apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1", "--rollback-seconds", "0"),
            ("apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1", "--rollback-seconds", "61"),
            ("confirm-display", "--token", "deadbeef"),
            ("revert-display", "--token", "deadbeef"),
        )
        for args in cases:
            with self.subTest(args=args):
                result = self.run_helper(*args)
                self.assertEqual(result.returncode, 2, (args, result.stdout, result.stderr))
        self.assertEqual(self.apply_lines(), [])
        self.assertFalse(self.state_file.exists())

    def test_a_rejected_kscreen_apply_restores_prior_state_and_cleans_up(self):
        self.fail_marker.write_text("1", encoding="utf-8")

        result = self.run_helper(
            "apply-display",
            "--output", str(self.OUTPUT_ID),
            "--mode", "m1",
            "--scale", "1.0",
        )

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("rejected", json.loads(result.stderr)["error"])
        self.assertFalse(self.state_file.exists())
        # The failed target change is followed by a restore of the prior mode.
        self.assertEqual(
            self.apply_lines(),
            [
                f"output.{self.OUTPUT_ID}.mode.m1 output.{self.OUTPUT_ID}.scale.1",
                f"output.{self.OUTPUT_ID}.mode.{self.PRIOR_MODE} "
                f"output.{self.OUTPUT_ID}.scale.{self.PRIOR_SCALE}",
            ],
        )

    def test_the_rollback_snapshot_exists_before_kscreen_runs(self):
        result = self.run_helper(
            "apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1",
            "--scale", "1.0", "--rollback-seconds", "5",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.order_log.read_text(encoding="utf-8").splitlines()[0],
            "state-present",
            "the snapshot must be on disk before kscreen-doctor applies",
        )
        self.run_helper("confirm-display", "--token", self.pending_token())

    def test_a_second_apply_is_rejected_while_a_change_is_pending(self):
        first = self.run_helper(
            "apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1",
            "--scale", "1.0", "--rollback-seconds", "5",
        )
        self.assertEqual(first.returncode, 0, first.stderr)
        token = self.pending_token()

        second = self.run_helper(
            "apply-display", "--output", str(self.OUTPUT_ID), "--mode", self.PRIOR_MODE,
            "--scale", self.PRIOR_SCALE, "--rollback-seconds", "5",
        )
        self.assertEqual(second.returncode, 2, second.stderr)
        self.assertIn("already awaiting confirmation", json.loads(second.stderr)["error"])
        self.assertTrue(self.state_file.exists(), "the pending snapshot is not overwritten")
        self.assertEqual(self.pending_token(), token)
        self.assertEqual(len(self.apply_lines()), 1, "the rejected apply never ran kscreen")

        self.run_helper("confirm-display", "--token", token)

    def test_failed_restore_keeps_the_snapshot_for_a_retry(self):
        applied = self.run_helper(
            "apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1",
            "--scale", "1.0", "--rollback-seconds", "5",
        )
        self.assertEqual(applied.returncode, 0, applied.stderr)
        token = self.pending_token()

        self.fail_always.write_text("1", encoding="utf-8")
        failed = self.run_helper("revert-display", "--token", token)
        self.assertEqual(failed.returncode, 2, failed.stderr)
        self.assertTrue(self.state_file.exists(), "a failed restore keeps the snapshot")
        self.assertEqual(self.pending_token(), token)

        self.fail_always.unlink()
        retried = self.run_helper("revert-display", "--token", token)
        self.assertEqual(retried.returncode, 0, retried.stderr)
        self.assertFalse(self.state_file.exists())
        self.assertEqual(
            self.apply_lines()[-1],
            f"output.{self.OUTPUT_ID}.mode.{self.PRIOR_MODE} "
            f"output.{self.OUTPUT_ID}.scale.{self.PRIOR_SCALE}",
        )

    def test_watchdog_keeps_the_snapshot_when_the_restore_fails(self):
        token = self.write_pending_state(expiresAt=time.time() + 0.05)
        self.fail_always.write_text("1", encoding="utf-8")

        waited = self.run_helper("rollback-wait", "--token", token,
                                 "--expires-at", str(time.time() + 0.05))
        self.assertEqual(waited.returncode, 2, waited.stderr)
        self.assertTrue(self.state_file.exists(), "the watchdog must not drop the snapshot")

        self.fail_always.unlink()
        retried = self.run_helper("rollback-wait", "--token", token,
                                  "--expires-at", str(time.time()))
        self.assertEqual(retried.returncode, 0, retried.stderr)
        self.assertTrue(json.loads(retried.stdout)["state"]["reverted"])
        self.assertFalse(self.state_file.exists())

    def test_confirm_rejects_an_expired_transaction(self):
        token = self.write_pending_state(expiresAt=time.time() - 1)

        result = self.run_helper("confirm-display", "--token", token)

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("expired", json.loads(result.stderr)["error"])
        self.assertTrue(self.state_file.exists(), "an expired snapshot is left to the watchdog")

    def test_tokens_must_be_thirty_two_lowercase_hex_characters(self):
        for bad in ("deadbeef", "A" * 32, "g" * 32, "a" * 31, "a" * 33, ""):
            with self.subTest(token=bad):
                result = self.run_helper("confirm-display", "--token", bad)
                self.assertEqual(result.returncode, 2, (bad, result.stdout, result.stderr))
                self.assertIn("token is not valid", json.loads(result.stderr)["error"])

        token = self.write_pending_state()
        mismatched = self.run_helper("confirm-display", "--token", "c" * 32)
        self.assertEqual(mismatched.returncode, 2, mismatched.stderr)
        self.assertIn("no pending display change", json.loads(mismatched.stderr)["error"])
        self.assertEqual(self.pending_token(), token)

    def test_a_corrupt_snapshot_is_ignored(self):
        self.write_pending_state(token="not-a-valid-token")

        state = json.loads(self.run_helper("read").stdout)["state"]["displays"]

        self.assertIsNone(state["pendingRollback"])

    def test_an_unsafe_runtime_directory_is_rejected_before_kscreen(self):
        target = self.root / "attacker-controlled"
        target.mkdir()
        self.state_file.parent.symlink_to(target, target_is_directory=True)

        result = self.run_helper(
            "apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1", "--scale", "1.0",
        )

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("not a real directory", json.loads(result.stderr)["error"])
        self.assertEqual(self.apply_lines(), [], "kscreen must not run for an unsafe directory")

    def test_the_runtime_directory_is_forced_to_0700(self):
        self.state_file.parent.mkdir(parents=True)
        os.chmod(self.state_file.parent, 0o755)

        result = self.run_helper(
            "apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1",
            "--scale", "1.0", "--rollback-seconds", "5",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.state_file.parent.stat().st_mode & 0o777,
            0o700,
        )
        self.run_helper("confirm-display", "--token", self.pending_token())

    def test_apply_requires_a_connected_enabled_output_with_a_valid_mode(self):
        variants = (
            {"connected": False},
            {"enabled": False},
            {"currentModeId": ""},
            {"currentModeId": "bad mode"},
            {"scale": float("nan")},
        )
        for override in variants:
            with self.subTest(override=override):
                payload = json.loads(self.payload.read_text(encoding="utf-8"))
                payload["outputs"][0].update(override)
                self.payload.write_text(json.dumps(payload), encoding="utf-8")
                result = self.run_helper(
                    "apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1",
                    "--scale", "1.0",
                )
                self.assertEqual(result.returncode, 2, (override, result.stdout, result.stderr))
                self.assertFalse(self.state_file.exists())

        self.assertEqual(self.apply_lines(), [])

    def test_confirm_rejects_a_token_from_another_transaction(self):
        applied = self.run_helper(
            "apply-display", "--output", str(self.OUTPUT_ID), "--mode", "m1",
            "--scale", "1.0", "--rollback-seconds", "5",
        )
        self.assertEqual(applied.returncode, 0, applied.stderr)
        current = self.pending_token()
        stale = "c" * 32
        self.write_pending_state(token=current, targetModeId="m1", targetScale=1.0)

        rejected = self.run_helper("confirm-display", "--token", stale)
        self.assertEqual(rejected.returncode, 2, rejected.stderr)
        self.assertTrue(self.state_file.exists())
        self.assertEqual(self.pending_token(), current)

        self.run_helper("confirm-display", "--token", current)


class CliTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.config = self.home / "config"
        self.config.mkdir()
        self.data = self.home / "data"
        self.data.mkdir()
        self.bin = self.home / "bin"
        self.bin.mkdir()
        fake = self.bin / "plasma-apply-cursortheme"
        fake.write_text(
            "#!/bin/sh\n"
            'if [ "$1" = "--list-themes" ]; then\n'
            '  echo " * Breeze Dark [breeze_cursors]"\n'
            "  exit 0\n"
            "fi\n"
            "exit 0\n",
            encoding="utf-8",
        )
        fake.chmod(0o755)
        self.env = {
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.config),
            "XDG_DATA_HOME": str(self.data),
            "XDG_DATA_DIRS": str(self.data),
            "PATH": str(self.bin),
            # Force the kwinrc fallback: unit tests must never talk to the
            # developer's live KWin session.
            "DBUS_SESSION_BUS_ADDRESS": "unix:path=/nonexistent",
        }

    def run_helper(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(HELPER), *args],
            capture_output=True,
            text=True,
            env=self.env,
            check=False,
        )

    def test_cli_read_prints_json_without_writing(self):
        kwinrc = self.config / "kwinrc"
        kwinrc.write_text("[Desktops]\nNumber=3\nRows=2\n", encoding="utf-8")
        before = kwinrc.read_bytes()

        result = self.run_helper("read")

        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["state"]["desktops"]["count"], 3)
        self.assertEqual(before, kwinrc.read_bytes())

    def test_cli_rejects_invalid_keyboard_value(self):
        result = self.run_helper("apply-keyboard", "--repeat-delay", "99")

        self.assertEqual(result.returncode, 2)
        self.assertFalse(json.loads(result.stderr)["ok"])
        self.assertFalse((self.config / "kcminputrc").exists())

    def test_cli_applies_valid_keyboard_value(self):
        result = self.run_helper("apply-keyboard", "--repeat-delay", "350", "--repeat-rate", "40")

        self.assertEqual(result.returncode, 0, result.stderr)
        text = (self.config / "kcminputrc").read_text(encoding="utf-8")
        self.assertIn("RepeatDelay=350", text)
        self.assertIn("RepeatRate=40", text)

    def test_cli_has_no_generic_config_write_flag(self):
        result = self.run_helper("apply-keyboard", "--key", "Foo", "--value", "bar")

        self.assertEqual(result.returncode, 2)
        self.assertFalse((self.config / "kcminputrc").exists())

    def test_cli_io_error_returns_structured_json_error(self):
        kcminputrc = self.config / "kcminputrc"
        kcminputrc.mkdir()

        result = self.run_helper("apply-keyboard", "--repeat-delay", "350")

        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Traceback", result.stderr)
        payload = json.loads(result.stderr)
        self.assertFalse(payload["ok"])
        self.assertTrue(payload["error"])

    def test_cli_read_reports_phase_two_domains_without_writing(self):
        result = self.run_helper("read")

        self.assertEqual(result.returncode, 0, result.stderr)
        state = json.loads(result.stdout)["state"]
        self.assertIn("pointer", state)
        self.assertIn("effects", state)
        self.assertIn("nightLight", state)
        self.assertEqual(state["pointer"], {"devices": [], "source": "unavailable"})
        self.assertEqual(
            state["effects"],
            {"blurEnabled": True, "animationSpeed": 1.0, "borderSize": "Normal", "borderSizeAuto": True},
        )
        self.assertEqual(state["nightLight"]["mode"], "DarkLight")
        self.assertEqual(list(self.config.iterdir()), [])

    def test_cli_rejects_invalid_pointer_arguments(self):
        for args in (
            ("apply-pointer", "--device", "event3", "--flat", "yes"),
            ("apply-pointer", "--device", "event3", "--accel", "2"),
            ("apply-pointer", "--device", "../event3", "--accel", "0.2"),
            ("apply-pointer", "--accel", "0.2"),
        ):
            with self.subTest(args=args):
                result = self.run_helper(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(list(self.config.iterdir()), [])

    def test_cli_rejects_invalid_effects_arguments(self):
        for args in (
            ("apply-effects", "--animation-speed", "5"),
            ("apply-effects", "--border-size", "Enormous"),
            ("apply-effects", "--blur", "maybe"),
        ):
            with self.subTest(args=args):
                result = self.run_helper(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(list(self.config.iterdir()), [])

    def test_cli_applies_valid_effects_without_a_bus(self):
        result = self.run_helper(
            "apply-effects", "--blur", "false", "--animation-speed", "1.25",
            "--border-size", "VeryLarge",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        kwinrc = (self.config / "kwinrc").read_text(encoding="utf-8")
        self.assertIn("blurEnabled=false", kwinrc)
        self.assertIn("BorderSize=VeryLarge", kwinrc)
        kdeglobals = (self.config / "kdeglobals").read_text(encoding="utf-8")
        self.assertIn("AnimationDurationFactor=1.25", kdeglobals)
        state = json.loads(result.stdout)["state"]["effects"]
        self.assertEqual(state, {
            "blurEnabled": False,
            "animationSpeed": 1.25,
            "borderSize": "VeryLarge",
            "borderSizeAuto": False,
        })

    def test_cli_rejects_invalid_night_light_arguments(self):
        for args in (
            ("apply-night-light", "--night-temp", "999"),
            ("apply-night-light", "--day-temp", "6501"),
            ("apply-night-light", "--mode", "Sunset"),
            ("apply-night-light", "--active", "on"),
        ):
            with self.subTest(args=args):
                result = self.run_helper(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse((self.config / "kwinrc").exists())

    def test_cli_applies_valid_night_light_without_a_bus(self):
        result = self.run_helper(
            "apply-night-light", "--active", "true", "--mode", "DarkLight",
            "--night-temp", "3400", "--day-temp", "6200",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        text = (self.config / "kwinrc").read_text(encoding="utf-8")
        self.assertIn("Active=true", text)
        self.assertIn("Mode=DarkLight", text)
        self.assertIn("NightTemperature=3400", text)
        self.assertIn("DayTemperature=6200", text)
        state = json.loads(result.stdout)["state"]["nightLight"]
        self.assertEqual(state["mode"], "DarkLight")
        self.assertEqual(state["nightTemperature"], 3400)
        self.assertEqual(state["dayTemperature"], 6200)


    def test_cli_read_reports_phase_three_domains_without_writing(self):
        result = self.run_helper("read")

        self.assertEqual(result.returncode, 0, result.stderr)
        state = json.loads(result.stdout)["state"]
        self.assertEqual(
            state["idleLock"],
            {"autolock": True, "lockOnResume": True, "timeoutMinutes": 5},
        )
        self.assertEqual(
            state["power"],
            {
                "currentProfile": "",
                "profileChoices": [],
                "powerState": "AC",
                "acSuspendMinutes": 15,
                "acSuspendAction": 0,
            },
        )
        self.assertEqual(state["displays"], {"outputs": [], "source": "unavailable", "pendingRollback": None})
        self.assertEqual(list(self.config.iterdir()), [])

    def test_cli_rejects_invalid_idle_lock_arguments(self):
        for args in (
            ("apply-idle-lock", "--timeout", "121"),
            ("apply-idle-lock", "--timeout", "-1"),
            ("apply-idle-lock", "--autolock", "yes"),
            ("apply-idle-lock", "--lock-on-resume", "maybe"),
        ):
            with self.subTest(args=args):
                result = self.run_helper(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse((self.config / "kscreenlockerrc").exists())

    def test_cli_applies_valid_idle_lock_without_a_bus(self):
        result = self.run_helper(
            "apply-idle-lock", "--autolock", "false",
            "--lock-on-resume", "false", "--timeout", "10",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        text = (self.config / "kscreenlockerrc").read_text(encoding="utf-8")
        self.assertIn("[Daemon]", text)
        self.assertIn("Autolock=false", text)
        self.assertIn("LockOnResume=false", text)
        self.assertIn("Timeout=10", text)
        state = json.loads(result.stdout)["state"]["idleLock"]
        self.assertEqual(state, {"autolock": False, "lockOnResume": False, "timeoutMinutes": 10})

    def test_cli_rejects_invalid_power_arguments(self):
        for args in (
            ("apply-power", "--ac-suspend-minutes", "241"),
            ("apply-power", "--ac-suspend-minutes", "-1"),
            ("apply-power", "--ac-suspend-action", "3"),
            ("apply-power", "--ac-suspend-action", "4"),
            ("apply-power", "--profile", "balanced"),
        ):
            with self.subTest(args=args):
                result = self.run_helper(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertFalse(json.loads(result.stderr)["ok"])
        self.assertFalse((self.config / "powerdevilrc").exists())

    def test_cli_applies_valid_power_without_a_bus(self):
        result = self.run_helper(
            "apply-power", "--ac-suspend-minutes", "20", "--ac-suspend-action", "8"
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        text = (self.config / "powerdevilrc").read_text(encoding="utf-8")
        self.assertIn("[AC][SuspendAndShutdown]", text)
        self.assertIn("AutoSuspendIdleTimeoutSec=1200", text)
        self.assertIn("AutoSuspendAction=8", text)
        state = json.loads(result.stdout)["state"]["power"]
        self.assertEqual(state["acSuspendMinutes"], 20)
        self.assertEqual(state["acSuspendAction"], 8)

    def test_cli_has_no_display_write_action(self):
        result = self.run_helper("apply-displays", "--width", "1920")

        self.assertEqual(result.returncode, 2)
        self.assertFalse((self.config / "kscreen-doctor").exists())


if __name__ == "__main__":
    unittest.main()
