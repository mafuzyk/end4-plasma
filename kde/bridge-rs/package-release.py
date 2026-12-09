#!/usr/bin/env python3
"""Generate the release pin for a Linux x86-64 bridge already built from the release source."""
import argparse
import hashlib
import json
import re
from pathlib import Path
import shutil


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag")
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)*)?", args.tag):
        parser.error("use a version tag such as v0.1.0-preview.1")
    if not args.binary.is_file() or not 20 <= args.binary.stat().st_size <= 16 * 1024 * 1024:
        parser.error("expected a regular bridge binary between 20 bytes and 16 MiB")
    data = args.binary.read_bytes()
    if data[:6] != b"\x7fELF\x02\x01" or data[18:20] != b"\x3e\x00":
        parser.error("expected a little-endian x86-64 ELF")
    name = "end4-kwin-bridge-linux-x86_64"
    args.output.mkdir(parents=True, exist_ok=False)
    out = args.output / name
    out.write_bytes(data)
    out.chmod(0o755)
    digest = hashlib.sha256(data).hexdigest()
    (args.output / "release-binary.json").write_text(
        json.dumps({"tag": args.tag, "sha256": digest, "size": len(data)}, indent=2) + "\n")
    (args.output / "SHA256SUMS").write_text(f"{digest}  {name}\n")
    shutil.copyfile(Path(__file__).resolve().parents[2] / "LICENSE", args.output / "LICENSE")
    print(f"{name}: {len(data)} bytes, SHA-256 {digest}")


if __name__ == "__main__":
    main()
