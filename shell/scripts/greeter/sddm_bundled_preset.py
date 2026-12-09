"""Publish one static SDDM wallpaper choice, never a path or file contents."""
import hashlib
import os
from pathlib import Path
import stat
import sys

STATE = Path("/var/lib/end4-plasma-sddm-preset")
LIGHT = STATE / "light"
LIGHT_SIZE = 19259
LIGHT_SHA256 = "b301f221b965951c842f5ca2ab471cc253516743a225959ebf07e828946d0076"


def is_bundled_light(source: Path) -> bool:
    if not source.is_absolute():
        return False
    try:
        fd = os.open(source, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size != LIGHT_SIZE:
                return False
            data = stream.read(LIGHT_SIZE + 1)
            return hashlib.sha256(data).hexdigest() == LIGHT_SHA256
    except OSError:
        return False


def publish(marker: Path, light: bool) -> bool:
    try:
        fd = os.open(marker, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
        try:
            info = os.fstat(fd)
            if (info.st_uid != os.geteuid() or not stat.S_ISREG(info.st_mode)
                    or info.st_nlink != 1 or info.st_size != 0):
                return False
            mode = 0o644 if light else 0o600
            if stat.S_IMODE(info.st_mode) != mode:
                os.fchmod(fd, mode)
            return True
        finally:
            os.close(fd)
    except OSError:
        return False


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: sddm_bundled_preset.py WALLPAPER")
    if os.geteuid() != 0 and LIGHT.exists():
        publish(LIGHT, is_bundled_light(Path(sys.argv[1])))
