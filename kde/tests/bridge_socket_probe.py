#!/usr/bin/env python3
"""Record every NDJSON line the bridge broadcasts to a unix-socket client.

Used by kde/tests/bridge_rust_integration.sh to prove that state reaches the
same socket KWinBridge.qml consumes.
"""

from __future__ import annotations

import select
import socket
import sys
import time


def main(argv: list[str]) -> int:
    path, output, duration = argv[0], argv[1], float(argv[2])
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.connect(path)
    deadline = time.monotonic() + duration
    buffer = b""
    with open(output, "a", encoding="utf-8") as sink:
        while time.monotonic() < deadline:
            ready, _, _ = select.select([client], [], [], 0.25)
            if not ready:
                continue
            chunk = client.recv(65536)
            if not chunk:
                break
            buffer += chunk
            while b"\n" in buffer:
                line, buffer = buffer.split(b"\n", 1)
                if line.strip():
                    sink.write(line.decode("utf-8", "replace") + "\n")
                    sink.flush()
    client.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
