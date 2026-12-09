"""Render actual theme controls and exercise them with keys; never talks to SDDM."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HARNESS = Path(__file__).resolve().parent / "sddm-mock/harness.qml"


def luminance(rgb):
    channels = [int(rgb[i:i+2], 16) / 255 for i in (1, 3, 5)]
    return sum(k * (c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4)
               for k, c in zip((0.2126, 0.7152, 0.0722), channels))


def probe(scheme, action):
    from collections import Counter
    from PyQt6.QtCore import QPointF, Qt
    from PyQt6.QtGui import QGuiApplication
    from PyQt6.QtQml import QQmlApplicationEngine
    from PyQt6.QtQuick import QQuickWindow
    from PyQt6.QtTest import QTest, QSignalSpy

    app = QGuiApplication(["sddm-theme-test", "w=1280", "h=720", f"scheme={scheme}"])
    engine = QQmlApplicationEngine()
    engine.load(str(HARNESS))
    win, = engine.rootObjects()
    assert isinstance(win, QQuickWindow)
    win.requestActivate()
    QTest.qWait(400)
    def walk(item):
        yield item
        for child in item.childItems():
            yield from walk(child)

    theme = next(c for c in walk(win.contentItem())
                 if c.metaObject().indexOfSignal("startLogin(QString,QString,int)") >= 0)
    if action in ("preset-light", "preset-dark"):
        theme.setProperty("followBundledPreset", True)
        QTest.qWait(100)
        assert theme.property("useBundledSelection")
        expected = action == "preset-light"
        assert theme.property("light") == expected
        assert theme.property("wallpaperName") == (
            "wallpaper-light-blurred.jpg" if expected else "wallpaper-blurred.jpg")
        print("bundled selector:", theme.property("wallpaperName"))
        path = os.environ.get("END4_QA_SDDM_SCREENSHOT")
        if path:
            assert win.grabWindow().save(path)
        return
    model = theme.property("sddmRef")
    model.setProperty("mode", "hang")
    if action != "colors":
        assert win.activeFocusItem().property("placeholderText") == "Password"
        QTest.keyClick(win, Qt.Key.Key_X)
        QTest.keyClick(win, Qt.Key.Key_Y)
        spy = QSignalSpy(theme.startLogin)
        if action == "button":
            QTest.keyClick(win, Qt.Key.Key_Tab)
            QTest.keyClick(win, Qt.Key.Key_Space)
        else:
            QTest.keyClick(win, Qt.Key.Key_Return)
        QTest.qWait(20)
        assert len(spy) == 1, f"{action}: expected one submit, got {len(spy)}"
        assert list(spy[0]) == ["stars", "xy", 0]
        assert (model.property("lastUsername"), model.property("lastPasswordLength"),
                model.property("lastSessionIndex")) == ("stars", "2", 0)
        return

    # The layout moves with font/locale; use the actual rendered label bounds.
    labels = list(walk(theme))
    frame = win.grabWindow()
    assert not frame.isNull()
    for caption in ("Log in", "S"):
        item = next(c for c in labels if c.isVisible() and c.property("text") == caption)
        origin = item.mapToScene(QPointF(0, 0))
        ratio = frame.devicePixelRatio()
        x, y = round(origin.x() * ratio), round(origin.y() * ratio)
        w, h = round(item.width() * ratio), round(item.height() * ratio)
        histogram = Counter(frame.pixelColor(px, py).name()
                            for px in range(x, x + w) for py in range(y, y + h))
        bg = histogram.most_common(1)[0][0]
        fg = item.property("color").name()
        assert fg != bg and histogram[fg] >= 2, (caption, fg, histogram.most_common(4))
        low, high = sorted((luminance(fg), luminance(bg)))
        contrast = (high + 0.05) / (low + 0.05)
        print(f"{scheme} {caption}: {fg} on {bg}: {contrast:.2f}:1")
        assert contrast >= 4.5, f"{caption}: {contrast:.2f}:1"
    # The icon must leave space inside the unchanged 44px click target.
    power = next(c for c in labels if str(c.property("iconSource")).endswith("icon-power-" + scheme + ".svg"))
    assert power.width() >= 44 and power.property("contentItem").width() <= power.width() * 0.6


@unittest.skipUnless(importlib.util.find_spec("PyQt6"), "PyQt6 not installed")
class GreeterControls(unittest.TestCase):
    def check_fixture(self, scheme, action):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=tmp, XDG_DATA_HOME=tmp,
                       XDG_RUNTIME_DIR=tmp, XDG_CACHE_HOME=tmp, QT_QPA_PLATFORM="offscreen",
                       QT_QUICK_BACKEND="software", QT_QPA_PLATFORMTHEME="",
                       DBUS_SESSION_BUS_ADDRESS=f"unix:path={tmp}/absent-bus")
            run = subprocess.run([sys.executable, __file__, "--probe", scheme, action],
                                 env=env, capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertNotIn("shadows", run.stderr)
            self.assertNotIn("Unable to assign", run.stderr)

    def test_enter(self):
        self.check_fixture("dark", "enter")

    def test_button(self):
        self.check_fixture("dark", "button")

    def test_dark_colors(self):
        self.check_fixture("dark", "colors")

    def test_light_colors(self):
        self.check_fixture("light", "colors")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--probe"]:
        probe(*sys.argv[2:])
    else:
        unittest.main()
