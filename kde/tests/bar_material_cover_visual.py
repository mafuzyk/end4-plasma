#!/usr/bin/env python3
"""Render the bar's material art rectangle with a square cover fixture.

Run via: xvfb-run -a python3 kde/tests/bar_material_cover_visual.py
"""
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from PyQt6.QtCore import QUrl
from PyQt6.QtGui import QColor, QGuiApplication, QImage
from PyQt6.QtQml import QQmlApplicationEngine
from PyQt6.QtQuick import QQuickWindow
from PyQt6.QtTest import QTest

path = Path(__file__).resolve().parents[2] / "shell/modules/ii/bar/Media.qml"
chunk = path.read_text().split("id: materialArtRect", 1)[1]
chunk = chunk.split("\n                    ColumnLayout", 1)[0].rstrip()
chunk = "Rectangle {\n id: materialArtRect\n" + chunk
chunk = chunk.replace("StyledImage {", "Image {").replace("MaterialSymbol {", "Item {")
chunk = chunk.replace("fill: 1", "").replace('text: "music_note"', "")
chunk = chunk.replace("iconSize: Appearance.font.pixelSize.normal", "")
chunk = chunk.replace("color: root.contentColor", "")
chunk = chunk.replace("Appearance.rounding.full", "13")
chunk = chunk.replace("Appearance.colors.colSecondaryContainer", '"#0000ff"')
app = QGuiApplication(sys.argv)
with TemporaryDirectory() as directory:
    file = Path(directory) / "cover.png"
    image = QImage(32, 32, QImage.Format.Format_RGB32)
    image.fill(QColor("#ff0000"))
    assert image.save(str(file))
    engine = QQmlApplicationEngine()
    engine.loadData(f"""
import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
Window {{
    id: root
    width: 26; height: 26; visible: true
    color: "#00ff00"
    property url displayedArtFilePath: "{QUrl.fromLocalFile(str(file)).toString()}"
    {chunk}
}}
""".replace("property url displayedArtFilePath", "property string displayedArtFilePath").encode())
    if not engine.rootObjects():
        raise SystemExit("Failed to load the isolated artwork fixture")
    QTest.qWait(400)
    window = engine.rootObjects()[0]
    assert isinstance(window, QQuickWindow)
    frame = window.grabWindow()
    if frame.isNull():
        raise SystemExit("Could not grab the artwork fixture")
    center = frame.pixelColor(frame.width() // 2, frame.height() // 2)
    if center.red() < 230 or center.green() > 20:
        raise SystemExit(f"Expected red cover center, got {center.name()}")
    for xy in ((0, 0), (25, 0), (0, 25), (25, 25)):
        color = frame.pixelColor(*xy)
        if color.green() < 230 or color.red() > 20:
            raise SystemExit(f"Artwork corner not clipped at {xy}: {color.name()}")
    print("Cover center visible and all four corners clipped")
