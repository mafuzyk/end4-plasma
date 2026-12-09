#!/usr/bin/env bash
# Link the KDE-only QML services into the vendored upstream shell.
# Run after replacing shell/ with a fresh upstream snapshot.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OVERLAY="$ROOT/kde/overlay/services"
TARGET="$ROOT/shell/services"

for name in KWinBackend KWinBridge KWinShortcuts CompatFocusGrab; do
    src="$OVERLAY/$name.qml"
    dst="$TARGET/$name.qml"
    if [ ! -f "$src" ]; then
        echo "missing overlay file: $src" >&2
        exit 1
    fi
    if [ -e "$dst" ] && [ ! -L "$dst" ]; then
        echo "warning: $dst exists and is not a symlink; leaving it untouched" >&2
        continue
    fi
    ln -sfn "../../kde/overlay/services/$name.qml" "$dst"
    echo "linked $dst"
done

if [ -e "$TARGET/kwinFullscreen.js" ] && [ ! -L "$TARGET/kwinFullscreen.js" ]; then
    echo "warning: $TARGET/kwinFullscreen.js exists and is not a symlink; leaving it untouched" >&2
else
    ln -sfn "../../kde/overlay/services/kwinFullscreen.js" "$TARGET/kwinFullscreen.js"
    echo "linked $TARGET/kwinFullscreen.js"
fi
