#!/usr/bin/env python3
"""Geometry assertions for the end4 lockscreen harness.

Reads the last END4GEOM line for a screen from a greeter log and
asserts the resolution-matrix invariants (addendum): cluster,
aux card, clock, VK chip, and message line never overlap; the
primary screen carries the cluster; secondary screens hide it
and show only the Locked label.

Usage:
  lockscreen_geometry_check.py LOG EXPECTED_W EXPECTED_H PRIMARY [SECONDARY]
Exit 0 = all assertions pass, 1 = failure (details on stdout).
"""

from __future__ import annotations

import re
import sys

RECT_RE = re.compile(r"(\w+)=(-?\d+),(-?\d+),(\d+)x(\d+)(\(hidden\))?")
TOKEN_RE = re.compile(r"(\w+)=([^\s]+)")


def parse_line(line: str):
    tokens = dict(TOKEN_RE.findall(line))
    rects = {}
    for name, x, y, w, h, hidden in RECT_RE.findall(line):
        rects[name] = (int(x), int(y), int(w), int(h), bool(hidden))
    return tokens, rects


def last_for_screen(lines, screen):
    for line in reversed(lines):
        if f"screen={screen} " in line or line.rstrip().endswith(f"screen={screen}"):
            return line
    return None


def overlaps(a, b, tolerance=0):
    ax, ay, aw, ah, _ = a
    bx, by, bw, bh, _ = b
    ox = min(ax + aw, bx + bw) - max(ax, bx)
    oy = min(ay + ah, by + bh) - max(ay, by)
    return ox > tolerance and oy > tolerance


def visible(rect):
    return rect is not None and not rect[4] and rect[2] > 0 and rect[3] > 0


def check_primary(tokens, rects, width, height, failures):
    size = tokens.get("size", "")
    if size != f"{width}x{height}":
        failures.append(f"size {size} != {width}x{height}")
    if tokens.get("primary") != "true":
        failures.append(f"primary={tokens.get('primary')} != true")
    for name in ("clusterHost", "mainIsland", "leftIsland", "rightIsland"):
        r = rects.get(name)
        if not visible(r):
            failures.append(f"{name} missing/hidden: {r}")
            continue
        x, y, w, h, _ = r
        if x < 0 or y < 0 or x + w > width + 2 or y + h > height + 2:
            failures.append(f"{name} out of screen: {r} in {width}x{height}")
    pairs = [
        ("clusterHost", "clock"),
        ("mainIsland", "clock"),
        ("mainIsland", "aux"),
        ("leftIsland", "rightIsland"),
        ("leftIsland", "vkChip"),
        ("mainIsland", "vkChip"),
        ("aux", "rightIsland"),
        ("aux", "clock"),
    ]
    for a_name, b_name in pairs:
        a, b = rects.get(a_name), rects.get(b_name)
        if visible(a) and visible(b) and overlaps(a, b):
            failures.append(f"overlap {a_name} {a} vs {b_name} {b}")
    # Message line sits above the field: its bottom may enter the
    # island padding zone (<= ~9px) but never the field itself.
    msg, island = rects.get("messageLine"), rects.get("mainIsland")
    if visible(msg) and visible(island):
        if msg[1] + msg[3] > island[1] + 9:
            failures.append(f"messageLine overlaps mainIsland: {msg} vs {island}")
    left, island = rects.get("leftIsland"), rects.get("mainIsland")
    if visible(left) and visible(island) and left[0] + left[2] > island[0] + 2:
        failures.append(f"leftIsland crosses mainIsland: {left} vs {island}")
    right = rects.get("rightIsland")
    if visible(right) and visible(island) and right[0] < island[0] + island[2] - 2:
        failures.append(f"rightIsland crosses mainIsland: {right} vs {island}")

    for side in (left, right):
        if visible(side) and visible(island) and (abs(side[1] - island[1]) > 1 or abs(side[3] - island[3]) > 1):
            failures.append(f"side capsule not vertically aligned: {side} vs {island}")
    keyboard = rects.get("vkChip")
    if visible(keyboard) and visible(right):
        if (keyboard[0] < right[0] or keyboard[1] < right[1]
                or keyboard[0] + keyboard[2] > right[0] + right[2]
                or keyboard[1] + keyboard[3] > right[1] + right[3]):
            failures.append(f"keyboard chip extends outside right capsule: {keyboard} vs {right}")


def check_secondary(tokens, rects, failures):
    if tokens.get("primary") != "false":
        failures.append(f"secondary primary={tokens.get('primary')} != false")
    for name in ("clusterHost", "mainIsland", "aux", "vkChip"):
        r = rects.get(name)
        if visible(r):
            failures.append(f"secondary shows {name}: {r}")
    locked = rects.get("lockedLabel")
    if not visible(locked):
        failures.append(f"secondary lockedLabel missing/hidden: {locked}")


def main() -> int:
    if len(sys.argv) < 5:
        print(__doc__)
        return 2
    log_path, width, height, primary = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
    secondary = sys.argv[5] if len(sys.argv) > 5 else None
    lines = open(log_path, errors="replace").read().splitlines()
    failures = []

    line = last_for_screen(lines, primary)
    if line is None:
        print(f"FAIL no END4GEOM for primary screen {primary}")
        return 1
    tokens, rects = parse_line(line)
    check_primary(tokens, rects, width, height, failures)
    print(f"primary {primary}: {line.strip()}")
    for key in ("snapshot", "blurred", "revealPasswordEnabled", "testState"):
        print(f"  {key}={tokens.get(key)}")

    if secondary:
        line2 = last_for_screen(lines, secondary)
        if line2 is None:
            failures.append(f"no END4GEOM for secondary screen {secondary}")
        else:
            tokens2, rects2 = parse_line(line2)
            check_secondary(tokens2, rects2, failures)
            print(f"secondary {secondary}: {line2.strip()}")

    if failures:
        for failure in failures:
            print(f"FAIL {failure}")
        return 1
    print("PASS geometry assertions")
    return 0


if __name__ == "__main__":
    sys.exit(main())
