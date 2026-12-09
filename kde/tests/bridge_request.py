#!/usr/bin/env python3
"""Send one NDJSON command to the bridge socket and print every reply line.

Unlike the one-shot CLI (which deliberately exits as soon as it sees a state
line), this collects for a fixed window, so tests can observe acks that follow
a state broadcast.

Usage: bridge_request.py SOCKET '<json>' [timeout-seconds]
"""

from __future__ import annotations

import select
import socket
import sys
import time


def main(argv: list[str]) -> int:
    path, payload = argv[0], argv[1]
    timeout = float(argv[2]) if len(argv) > 2 else 3.0
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.connect(path)
    client.sendall((payload + "\n").encode())
    deadline = time.monotonic() + timeout
    buffer = b""
    while time.monotonic() < deadline:
        ready, _, _ = select.select([client], [], [], max(0.0, deadline - time.monotonic()))
        if not ready:
            break
        chunk = client.recv(65536)
        if not chunk:
            break
        buffer += chunk
        while b"\n" in buffer:
            line, buffer = buffer.split(b"\n", 1)
            if line.strip():
                print(line.decode("utf-8", "replace"), flush=True)
    client.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
