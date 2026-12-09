#!/usr/bin/env python3
"""Test-only fake MPRIS player for lockscreen_greeter_virtual.sh.

Exposes one track on the session bus so the greeter's MultiplexerModel
sees a real (fake) player. This file is used ONLY by the harness,
inside its sandbox dbus session; it is never installed and never runs
in production. The shipped theme contains no sample data: without a
player like this it renders the identity island instead.
"""

from __future__ import annotations

import os
import sys

import gi

gi.require_version("GLib", "2.0")
gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib

BUS_NAME = "org.mpris.MediaPlayer2.end4test"
TITLE = "Harness Track"
ARTIST = "Harness Artist"
LENGTH_US = 180_000_000
POSITION_US = 30_000_000

INTROSPECTION = """
<node>
  <interface name="org.mpris.MediaPlayer2">
    <property name="CanQuit" type="b" access="read"/>
    <property name="CanRaise" type="b" access="read"/>
    <property name="HasTrackList" type="b" access="read"/>
    <property name="Identity" type="s" access="read"/>
    <property name="DesktopEntry" type="s" access="read"/>
    <property name="SupportedUriSchemes" type="as" access="read"/>
    <property name="SupportedMimeTypes" type="as" access="read"/>
    <method name="Quit"/>
    <method name="Raise"/>
  </interface>
  <interface name="org.mpris.MediaPlayer2.Player">
    <property name="PlaybackStatus" type="s" access="read"/>
    <property name="LoopStatus" type="s" access="readwrite"/>
    <property name="Rate" type="d" access="readwrite"/>
    <property name="Shuffle" type="b" access="readwrite"/>
    <property name="Metadata" type="a{sv}" access="read"/>
    <property name="Volume" type="d" access="readwrite"/>
    <property name="Position" type="x" access="read"/>
    <property name="MinimumRate" type="d" access="read"/>
    <property name="MaximumRate" type="d" access="read"/>
    <property name="CanGoNext" type="b" access="read"/>
    <property name="CanGoPrevious" type="b" access="read"/>
    <property name="CanPlay" type="b" access="read"/>
    <property name="CanPause" type="b" access="read"/>
    <property name="CanSeek" type="b" access="read"/>
    <property name="CanControl" type="b" access="read"/>
    <method name="Next"/>
    <method name="Previous"/>
    <method name="Pause"/>
    <method name="PlayPause"/>
    <method name="Stop"/>
    <method name="Play"/>
    <method name="Seek"><arg name="offset" type="x" direction="in"/></method>
    <method name="SetPosition"><arg name="track_id" type="o" direction="in"/><arg name="position" type="x" direction="in"/></method>
    <method name="OpenUri"><arg name="uri" type="s" direction="in"/></method>
    <signal name="Seeked"><arg name="position" type="x"/></signal>
  </interface>
  <interface name="org.freedesktop.DBus.Properties"/>
</node>
"""


def art_url() -> str:
    path = os.path.join(os.environ["XDG_RUNTIME_DIR"], "end4-fake-art.png")
    try:
        from PIL import Image

        if not os.path.exists(path):
            im = Image.new("RGB", (200, 200), (122, 63, 82))
            for y in range(200):
                for x in range(200):
                    im.putpixel((x, y), (122 + x // 3, 63 + y // 4, 92))
            im.save(path)
    except Exception:
        return ""
    return "file://" + path if os.path.exists(path) else ""


class FakePlayer:
    def __init__(self) -> None:
        self.playing = True
        self.art = art_url()
        self.connection = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        node = Gio.DBusNodeInfo.new_for_xml(INTROSPECTION)
        self.root_iface = node.interfaces[0]
        self.player_iface = node.interfaces[1]
        self.object_path = "/org/mpris/MediaPlayer2"
        self.connection.register_object(
            self.object_path, self.root_iface, self.on_method, self.on_get_property, None
        )
        self.connection.register_object(
            self.object_path, self.player_iface, self.on_method, self.on_get_property, None
        )

    def metadata(self):
        meta = {
            "mpris:trackid": GLib.Variant("o", "/org/mpris/MediaPlayer2/Track/1"),
            "xesam:title": GLib.Variant("s", TITLE),
            "xesam:artist": GLib.Variant("as", [ARTIST]),
            "xesam:album": GLib.Variant("s", "Harness Album"),
            "xesam:albumArtist": GLib.Variant("as", [ARTIST]),
            "xesam:length": GLib.Variant("x", LENGTH_US),
        }
        if self.art:
            meta["mpris:artUrl"] = GLib.Variant("s", self.art)
        return GLib.Variant("a{sv}", meta)

    def on_get_property(self, _conn, _sender, _path, iface, prop):
        name = iface  # Gio supplies the interface name as a string.
        if name.endswith(".Player"):
            values = {
                "PlaybackStatus": GLib.Variant("s", "Playing" if self.playing else "Paused"),
                "LoopStatus": GLib.Variant("s", "None"),
                "Rate": GLib.Variant("d", 1.0),
                "Shuffle": GLib.Variant("b", False),
                "Metadata": self.metadata(),
                "Volume": GLib.Variant("d", 0.5),
                "Position": GLib.Variant("x", POSITION_US),
                "MinimumRate": GLib.Variant("d", 1.0),
                "MaximumRate": GLib.Variant("d", 1.0),
                "CanGoNext": GLib.Variant("b", True),
                "CanGoPrevious": GLib.Variant("b", True),
                "CanPlay": GLib.Variant("b", True),
                "CanPause": GLib.Variant("b", True),
                "CanSeek": GLib.Variant("b", False),
                "CanControl": GLib.Variant("b", True),
            }
        else:
            values = {
                "CanQuit": GLib.Variant("b", False),
                "CanRaise": GLib.Variant("b", False),
                "HasTrackList": GLib.Variant("b", False),
                "Identity": GLib.Variant("s", "End4 Test Player"),
                "DesktopEntry": GLib.Variant("s", "end4test"),
                "SupportedUriSchemes": GLib.Variant("as", []),
                "SupportedMimeTypes": GLib.Variant("as", []),
            }
        return values.get(prop)

    def on_method(self, _conn, _sender, _path, _iface, method, _params, invocation):
        if method == "PlayPause":
            self.playing = not self.playing
            self.emit_playback_changed()
        elif method == "Play":
            self.playing = True
            self.emit_playback_changed()
        elif method in ("Pause", "Stop"):
            self.playing = False
            self.emit_playback_changed()
        invocation.return_value(None)

    def emit_playback_changed(self):
        changed = {
            "PlaybackStatus": GLib.Variant(
                "s", "Playing" if self.playing else "Paused"
            )
        }
        self.connection.emit_signal(
            None,
            self.object_path,
            "org.freedesktop.DBus.Properties",
            "PropertiesChanged",
            GLib.Variant(
                "(sa{sv}as)",
                ("org.mpris.MediaPlayer2.Player", changed, []),
            ),
        )


def main() -> int:
    player = FakePlayer()
    owner = Gio.bus_own_name(
        Gio.BusType.SESSION,
        BUS_NAME,
        Gio.BusNameOwnerFlags.NONE,
        None,
        None,
        lambda _c, name: print(f"fake-mpris owning {name}", flush=True),
    )
    loop = GLib.MainLoop()
    print("fake-mpris ready", flush=True)
    try:
        loop.run()
    except KeyboardInterrupt:
        pass
    Gio.bus_unown_name(owner)
    del player
    return 0


if __name__ == "__main__":
    sys.exit(main())
