#!/usr/bin/env python3
"""Atomically write the greeter snapshot JSON.

Usage: write_snapshot.py DEST_PATH JSON_TEXT

The JSON arrives as a single argv element (the shell passes it through
execDetached's argv array, so no shell quoting is involved). The payload is
validated before anything touches disk:

- must be a JSON object with "schema": 1
- no forbidden keys anywhere (city/location, coordinates, window titles,
  notifications, SSIDs, media, password material) -- defense in depth behind
  the allowlist builder in shell/services/greeter_snapshot.js

Write protocol: create the destination directory (0755), write a temp file
in the same directory, fsync, chmod 0644, os.rename() over the destination,
fsync the directory. Readers therefore see either the old complete file or
the new complete file, never a partial write.
"""

import json
import os
import sys
import tempfile
from urllib.parse import quote

FORBIDDEN_KEYS = {
    "city",
    "location",
    "lat",
    "lon",
    "latitude",
    "longitude",
    "coordinates",
    "windowtitle",
    "window_title",
    "title",
    "notification",
    "notifications",
    "ssid",
    "password",
    "secret",
    "clipboard",
    "media",
    "track",
    "artist",
    "calendar",
    "event",
    "events",
}


FORBIDDEN_NORMALIZED = {k.replace("_", "").replace("-", "") for k in FORBIDDEN_KEYS}


def find_forbidden(obj):
    if isinstance(obj, dict):
        for key, value in obj.items():
            normalized = str(key).lower().replace("_", "").replace("-", "")
            # Exact match for short keys (a "lat" substring test would also
            # hit innocent keys like "palette"); window titles usually ride
            # inside longer keys (focusedWindowTitle), so those match by
            # substring.
            if normalized in FORBIDDEN_NORMALIZED or "title" in normalized:
                return str(key)
            hit = find_forbidden(value)
            if hit is not None:
                return hit
    elif isinstance(obj, list):
        for item in obj:
            hit = find_forbidden(item)
            if hit is not None:
                return hit
    return None


def _atomic_write(directory, dest, text, mode):
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".snapshot.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, mode)
        os.rename(tmp, dest)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise

def main(argv):
    if len(argv) != 3:
        print("usage: write_snapshot.py DEST_PATH JSON_TEXT", file=sys.stderr)
        return 2
    dest = argv[1]
    try:
        data = json.loads(argv[2])
    except ValueError as exc:
        print(f"greeter-snapshot: invalid JSON: {exc}", file=sys.stderr)
        return 2
    if not isinstance(data, dict) or data.get("schema") != 1:
        print("greeter-snapshot: payload must be an object with schema == 1",
              file=sys.stderr)
        return 2
    hit = find_forbidden(data)
    if hit is not None:
        print(f"greeter-snapshot: forbidden key in payload: {hit}",
              file=sys.stderr)
        return 2

    directory = os.path.dirname(os.path.abspath(dest))
    os.makedirs(directory, mode=0o755, exist_ok=True)
    # The greeter directory is dedicated to this file; enforce the contract
    # mode even if it pre-existed with stricter/looser permissions.
    os.chmod(directory, 0o755)

    text = json.dumps(data, indent=2, sort_keys=False) + "\n"
    # QtCore.Settings can read this file in the real greeter without
    # enabling unrestricted local-file XMLHttpRequest. Percent-encoding
    # keeps INI escape sequences, newlines and Unicode out of its grammar.
    payload = "[General]\npayload=" + quote(text, safe="") + "\n"
    _atomic_write(directory, os.path.join(directory, "snapshot.ini"), payload, 0o600)
    _atomic_write(directory, dest, text, 0o644)
    try:
        dir_fd = os.open(directory, os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except OSError:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
