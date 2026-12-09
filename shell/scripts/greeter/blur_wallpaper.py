"""Generate a local KScreenLocker wallpaper derivative; do not use in SDDM."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def generate(source: Path, destination: Path) -> None:
    magick = shutil.which("magick") or shutil.which("convert")
    if not magick:
        raise RuntimeError("ImageMagick not installed")
    if not source.is_absolute() or not source.is_file():
        raise ValueError("wallpaper must be an existing absolute file")
    destination.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=".wallpaper.", suffix=".tmp", dir=destination.parent)
    os.close(fd)
    try:
        subprocess.run(
            [magick, f"{source}[0]", "-auto-orient", "-resize", "1920x1920>",
             "-blur", "0x14", "-colorspace", "sRGB", "-strip", f"jpeg:{name}"],
            check=True, timeout=30,
        )
        os.replace(name, destination)
    finally:
        Path(name).unlink(missing_ok=True)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: blur_wallpaper.py SOURCE DESTINATION")
    try:
        generate(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(f"greeter-wallpaper: {exc}")
