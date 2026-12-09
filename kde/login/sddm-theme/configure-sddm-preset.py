#!/usr/bin/env python3
"""Opt in one account to the SDDM theme's bundled wallpaper selector.

No changes to SDDM configuration, services, or authentication.
"""
import os
from pathlib import Path
import pwd
import stat
import sys
import tempfile

STATE = Path("/var/lib/end4-plasma-sddm-preset")


def install(account: str) -> None:
    record = pwd.getpwnam(account)
    if record.pw_uid == 0:
        raise ValueError("select a non-root desktop user")
    if STATE.exists() or STATE.is_symlink():
        raise FileExistsError(f"{STATE} already exists")
    with tempfile.TemporaryDirectory(prefix=".end4-sddm-preset-", dir=STATE.parent) as tmp:
        stage = Path(tmp) / "state"
        stage.mkdir(mode=0o755)
        stage.chmod(0o755)
        enabled = stage / "enabled"
        enabled.touch()
        enabled.chmod(0o644)
        light = stage / "light"
        light.touch()
        os.chown(light, record.pw_uid, record.pw_gid)
        light.chmod(0o600)
        stage.rename(STATE)


def disable() -> None:
    info = STATE.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != 0:
        raise ValueError("refusing to remove unexpected selector directory")
    expected = {"enabled", "light"}
    if {p.name for p in STATE.iterdir()} != expected:
        raise ValueError("refusing to remove a selector with unexpected contents")
    for name in expected:
        if not stat.S_ISREG((STATE / name).lstat().st_mode):
            raise ValueError("refusing to remove an unexpected selector entry")
    for name in expected:
        (STATE / name).unlink()
    STATE.rmdir()


if __name__ == "__main__":
    if os.geteuid() != 0 or len(sys.argv) != 2:
        sys.exit("run as administrator: configure-sddm-preset.py DESKTOP_USER | --disable")
    try:
        if sys.argv[1] == "--disable":
            disable()
        else:
            install(sys.argv[1])
    except (OSError, KeyError, ValueError) as exc:
        sys.exit(f"SDDM bundled wallpaper selector: {exc}")
