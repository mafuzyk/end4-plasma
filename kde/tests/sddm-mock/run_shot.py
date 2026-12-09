#!/usr/bin/env python3
"""PyQt6 runner for the SDDM mock harness (test-scoped fixtures only).

Loads harness.qml, waits for it to settle, grabs the window with
QQuickWindow.grabWindow() and saves a PNG. Usage:
  QT_QPA_PLATFORM=offscreen python3 run_shot.py harness.qml -- \
      scheme=dark state=idle out=/abs/path.png [scale=1.25] [users=1|2|0] [w=.. h=..]
"""
import sys
from pathlib import Path

from PyQt6.QtCore import QTimer
from PyQt6.QtGui import QGuiApplication
from PyQt6.QtQml import QQmlApplicationEngine
from PyQt6.QtQuick import QQuickWindow


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: run_shot.py harness.qml -- key=value ...", file=sys.stderr)
        return 2
    qml_path = str(Path(sys.argv[1]).resolve())
    params = {}
    for arg in sys.argv[2:]:
        if "=" in arg:
            k, v = arg.split("=", 1)
            params[k] = v
    out = params.get("out", "/tmp/opencode/sddm-mock.png")

    app = QGuiApplication([*sys.argv, "externalCapture=1"])
    engine = QQmlApplicationEngine()
    engine.load(qml_path)
    roots = engine.rootObjects()
    if not roots:
        print("failed to load harness.qml", file=sys.stderr)
        return 1
    window = roots[0]

    if not isinstance(window, QQuickWindow):
        print("not a QQuickWindow", file=sys.stderr)
        return 1

    def shoot():
        image = window.grabWindow()
        if image.isNull():
            print("grabWindow returned null image", file=sys.stderr)
            app.exit(1)
            return
        if not image.save(out):
            print(f"failed to save {out}", file=sys.stderr)
            app.exit(1)
            return
        print(f"saved {out} {image.width()}x{image.height()}")
        app.quit()

    QTimer.singleShot(4000, shoot)
    QTimer.singleShot(15000, lambda: app.exit(1))
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
