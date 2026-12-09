#!/usr/bin/env python3
"""Capture the end4-plasma SDDM theme with the real sddm-greeter.

Runs the extracted sddm-greeter binary (never installed on the host)
in --test-mode under a private Xvfb per resolution, screenshots the
X root window with ImageMagick `import`, and terminates only the
exact process groups it spawned. Test-mode greeter data comes from
the greeter's own fake daemon (real local users/sessions/hostname
as far as test mode exposes them); typed text is the disposable
fixture string "fixture-pass", never a real password. No live
session is touched and the display manager is never switched.

Examples:
  python3 kde/tests/sddm_theme_greeter.py --single 1920x1080 --scheme dark
  python3 kde/tests/sddm_theme_greeter.py --matrix
"""
import argparse
import ctypes
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
THEME_SRC = ROOT / "kde/login/sddm-theme/end4-plasma"
DEFAULT_GREETER = "/tmp/opencode/sddm-extract/usr/bin/sddm-greeter-qt6"
FIXTURE_PASSWORD = "fixture-pass"

def _configure_x11(x11):
    """Explicit signatures for every libX11 call used below.

    Without argtypes/restype, ctypes truncates Display* pointers to
    C int and libX11 dereferences the invalid pointer (SIGSEGV in
    XQueryTree/XCloseDisplay, confirmed via coredumpctl 2026-12-09).
    Screenshot capture itself is the `import` subprocess, not ctypes.
    """
    x11.XOpenDisplay.restype = ctypes.c_void_p
    x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
    x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
    x11.XDefaultRootWindow.restype = ctypes.c_ulonglong
    x11.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
    x11.XQueryTree.argtypes = [ctypes.c_void_p, ctypes.c_ulonglong,
                               ctypes.POINTER(ctypes.c_ulonglong),
                               ctypes.POINTER(ctypes.c_ulonglong),
                               ctypes.POINTER(ctypes.POINTER(ctypes.c_ulonglong)),
                               ctypes.POINTER(ctypes.c_uint)]
    x11.XGetGeometry.argtypes = [ctypes.c_void_p, ctypes.c_ulonglong,
                                 ctypes.POINTER(ctypes.c_ulonglong),
                                 ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int),
                                 ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint),
                                 ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint)]
    x11.XUnmapWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulonglong]
    x11.XFlush.argtypes = [ctypes.c_void_p]
    x11.XSetInputFocus.argtypes = [ctypes.c_void_p, ctypes.c_ulonglong,
                                   ctypes.c_int, ctypes.c_ulonglong]
    x11.XKeysymToKeycode.restype = ctypes.c_ubyte
    x11.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulonglong]
    return x11


def _configure_xtst(xtst):
    xtst.XTestFakeKeyEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                                       ctypes.c_int, ctypes.c_ulonglong]
    xtst.XTestFakeKeyEvent.restype = ctypes.c_int
    return xtst


def _load_x11():
    return _configure_x11(ctypes.CDLL("libX11.so.6"))


def _load_xtst():
    return _configure_xtst(ctypes.CDLL("libXtst.so.6"))


CAPTURES = [
    # (w, h, scheme, scale, state, label)
    (1280, 720, "dark", "1.0", "idle", "dark-1280x720"),
    (1366, 768, "dark", "1.0", "idle", "dark-1366x768"),
    (1920, 1080, "dark", "1.0", "idle", "dark-1920x1080"),
    (2560, 1440, "dark", "1.0", "idle", "dark-2560x1440"),
    (3440, 1440, "dark", "1.0", "idle", "dark-3440x1440"),
    (3840, 2160, "dark", "2.0", "idle", "dark-3840x2160-scale2"),
    (1920, 1080, "light", "1.0", "idle", "light-1920x1080"),
    (1920, 1080, "dark", "1.25", "idle", "dark-1920x1080-scale125"),
    (1920, 1080, "dark", "2.0", "idle", "dark-1920x1080-scale2"),
    (1920, 1080, "dark", "1.0", "typing", "dark-1920x1080-typing"),
    (1920, 1080, "dark", "1.0", "submit", "dark-1920x1080-submit"),
    (1920, 1080, "dark", "1.0", "caps", "dark-1920x1080-caps"),
]

_display_counter = 170


def next_display() -> int:
    global _display_counter
    while True:
        _display_counter += 1
        if not Path(f"/tmp/.X11-unix/X{_display_counter}").exists():
            return _display_counter


def prepare_theme(dst: Path, scheme: str, scale: str) -> None:
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(THEME_SRC, dst)
    conf = (dst / "presets" / scheme / "theme.conf").read_text()
    lines = []
    for line in conf.splitlines():
        if line.startswith("Scale="):
            line = f"Scale={scale}"
        lines.append(line)
    (dst / "theme.conf").write_text("\n".join(lines) + "\n")


def top_level_windows(display_name: str):
    """[(xid, width, height), ...] for top-level windows."""
    x11 = _load_x11()
    display = ctypes.c_void_p(x11.XOpenDisplay(display_name.encode()))
    if not display:
        return []
    try:
        root = ctypes.c_ulonglong(x11.XDefaultRootWindow(display))
        children = ctypes.POINTER(ctypes.c_ulonglong)()
        returned = ctypes.c_ulonglong()
        nchildren = ctypes.c_uint()
        root_out = ctypes.c_ulonglong()
        if not x11.XQueryTree(display, root, ctypes.byref(root_out), ctypes.byref(returned),
                              ctypes.byref(children), ctypes.byref(nchildren)) or not nchildren.value:
            return []
        result = []
        for i in range(nchildren.value):
            win = children[i]
            w_ret, h_ret = ctypes.c_uint(), ctypes.c_uint()
            x_ret, y_ret = ctypes.c_int(), ctypes.c_int()
            root_ret = ctypes.c_ulonglong()
            border = ctypes.c_uint()
            depth = ctypes.c_uint()
            if x11.XGetGeometry(display, win, ctypes.byref(root_ret), ctypes.byref(x_ret),
                                ctypes.byref(y_ret), ctypes.byref(w_ret), ctypes.byref(h_ret),
                                ctypes.byref(border), ctypes.byref(depth)):
                result.append((int(win), w_ret.value, h_ret.value))
        return result
    finally:
        x11.XCloseDisplay(display)


def hide_nonfullscreen_windows(display_name: str, screen_w: int, screen_h: int) -> None:
    """Unmap every top-level window except the fullscreen greeter.

    The greeter force-loads Qt's virtual keyboard as a separate
    window; it is greeter chrome, not theme UI, and under Xvfb
    there is no touch device justifying it. Theme code is untouched.
    """
    x11 = _load_x11()
    display = ctypes.c_void_p(x11.XOpenDisplay(display_name.encode()))
    if not display:
        return
    try:
        # XQueryTree returns stacking order (bottom first): the
        # greeter surface is the first fullscreen window; the
        # virtual-keyboard panel is a later fullscreen-sized
        # transparent window on top of it.
        seen_greeter = False
        for (xid, w, h) in top_level_windows(display_name):
            if w >= screen_w and h >= screen_h and not seen_greeter:
                seen_greeter = True
                continue
            x11.XUnmapWindow(display, xid)
        x11.XFlush(display)
    finally:
        x11.XCloseDisplay(display)


def xtest_type(display_name: str, text: str) -> None:
    x11 = _load_x11()
    xtst = _load_xtst()
    x11.XOpenDisplay.restype = ctypes.c_void_p
    display = ctypes.c_void_p(x11.XOpenDisplay(display_name.encode()))
    if not display:
        raise RuntimeError(f"cannot open display {display_name}")
    try:
        # Focus the largest top-level window (the greeter surface).
        windows = top_level_windows(display_name)
        if windows:
            best = max(windows, key=lambda t: t[1] * t[2])[0]
            x11.XSetInputFocus(display, best, 1, 0)  # RevertToParent, CurrentTime
        x11.XFlush(display)
        time.sleep(0.3)
        for ch in text:
            keysym = ord(ch)
            keycode = x11.XKeysymToKeycode(display, keysym)
            xtst.XTestFakeKeyEvent(display, keycode, True, 0)
            xtst.XTestFakeKeyEvent(display, keycode, False, 0)
            x11.XFlush(display)
            time.sleep(0.05)
    finally:
        x11.XCloseDisplay(display)


def xtest_caps_lock(display_name: str) -> None:
    x11 = _load_x11()
    xtst = _load_xtst()
    x11.XOpenDisplay.restype = ctypes.c_void_p
    display = ctypes.c_void_p(x11.XOpenDisplay(display_name.encode()))
    if not display:
        raise RuntimeError(f"cannot open display {display_name}")
    try:
        keycode = x11.XKeysymToKeycode(display, 0xFFE5)  # Caps_Lock
        xtst.XTestFakeKeyEvent(display, keycode, True, 0)
        xtst.XTestFakeKeyEvent(display, keycode, False, 0)
        x11.XFlush(display)
    finally:
        x11.XCloseDisplay(display)


def terminate_group(proc) -> None:
    if proc.poll() is not None:
        return
    try:
        os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            proc.kill()
        proc.wait(timeout=5)


def capture(greeter: str, work: Path, out_dir: Path, w: int, h: int,
            scheme: str, scale: str, state: str, label: str) -> Path:
    out_png = out_dir / f"sddm-{label}.png"
    theme_dir = work / f"theme-{label}"
    prepare_theme(theme_dir, scheme, scale)
    disp_num = next_display()
    display = f":{disp_num}"
    env = dict(os.environ)
    env["DISPLAY"] = display
    env["QT_QPA_PLATFORM"] = "xcb"
    # Keep Qt's on-screen keyboard out of the capture: there is no
    # touch input device under Xvfb and it would cover the card.
    env["QT_IM_MODULE"] = "none"
    env.pop("XAUTHORITY", None)
    log_path = work / f"greeter-{label}.log"

    xvfb = subprocess.Popen(
        ["Xvfb", display, "-screen", "0", f"{w}x{h}x24"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    greeter_proc = None
    try:
        for _ in range(50):
            if Path(f"/tmp/.X11-unix/X{disp_num}").exists():
                break
            time.sleep(0.1)
        with open(log_path, "wb") as log:
            greeter_proc = subprocess.Popen(
                ["dbus-run-session", "--", greeter, "--test-mode", "--theme", str(theme_dir)],
                env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        time.sleep(4)
        if greeter_proc.poll() is not None:
            tail = log_path.read_text(errors="replace")[-2000:]
            raise RuntimeError(f"greeter exited early for {label}:\n{tail}")

        if state in ("typing", "submit", "caps"):
            xtest_type(display, FIXTURE_PASSWORD)
        if state == "caps":
            xtest_caps_lock(display)
            time.sleep(0.4)
        if state == "submit":
            xtest_type(display, "\r")
            time.sleep(2.0)
        elif state in ("typing", "caps"):
            time.sleep(0.6)

        hide_nonfullscreen_windows(display, w, h)
        time.sleep(0.3)
        subprocess.run(["import", "-window", "root", "-display", display, str(out_png)],
                       check=True, timeout=30, env={**env, "DISPLAY": display})
        if not out_png.exists() or out_png.stat().st_size == 0:
            raise RuntimeError(f"screenshot missing for {label}")
        return out_png
    finally:
        if greeter_proc is not None:
            terminate_group(greeter_proc)
        terminate_group(xvfb)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--greeter-bin", default=os.environ.get("SDDM_GREETER_BIN", DEFAULT_GREETER))
    parser.add_argument("--out-dir", default="/tmp/opencode/end4-sddm-shots")
    parser.add_argument("--work-dir", default="/tmp/opencode/end4-sddm-work")
    parser.add_argument("--single", metavar="WxH", help="capture one resolution, e.g. 1920x1080")
    parser.add_argument("--scheme", default="dark", choices=["dark", "light"])
    parser.add_argument("--scale", default="1.0")
    parser.add_argument("--state", default="idle", choices=["idle", "typing", "submit", "caps"])
    parser.add_argument("--matrix", action="store_true", help="run the full resolution/state matrix")
    args = parser.parse_args()

    if not Path(args.greeter_bin).exists():
        print(f"greeter binary not found: {args.greeter_bin}\n"
              "Fetch it without installing, e.g.:\n"
              "  curl -sL -o /tmp/opencode/sddm.tar.zst "
              "https://geo.mirror.pkgbuild.com/extra/os/x86_64/sddm-0.21.0-7-x86_64.pkg.tar.zst\n"
              "  mkdir -p /tmp/opencode/sddm-extract && bsdtar -xf /tmp/opencode/sddm.tar.zst "
              "-C /tmp/opencode/sddm-extract", file=sys.stderr)
        return 2

    out_dir = Path(args.out_dir)
    work = Path(args.work_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    work.mkdir(parents=True, exist_ok=True)

    if args.matrix:
        jobs = CAPTURES
    else:
        if not args.single:
            parser.error("--single WxH or --matrix is required")
        w_str, h_str = args.single.lower().split("x", 1)
        label = f"{args.scheme}-{w_str}x{h_str}"
        if args.scale != "1.0":
            label += f"-scale{args.scale.replace('.', '')}"
        if args.state != "idle":
            label += f"-{args.state}"
        jobs = [(int(w_str), int(h_str), args.scheme, args.scale, args.state, label)]

    failures = 0
    for (w, h, scheme, scale, state, label) in jobs:
        png = out_dir / f"sddm-{label}.png"
        print(f"capture {label} ({w}x{h} {scheme} scale={scale} {state}) -> {png}", flush=True)
        try:
            capture(args.greeter_bin, work, out_dir, w, h, scheme, scale, state, label)
            print(f"  ok {png.stat().st_size} bytes", flush=True)
        except Exception as exc:  # keep going over the matrix
            failures += 1
            print(f"  FAIL {label}: {exc}", file=sys.stderr, flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
