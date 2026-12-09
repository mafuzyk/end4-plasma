#!/usr/bin/env bash
# Install the end4-pC KDE port into the user profile.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
BIN_DIR="$HOME/.local/bin"

echo "==> Installing KWin bridge script"
install -d "$DATA_HOME/kwin/scripts/end4-pc-bridge"
cp -r "$ROOT/kde/kwin/end4-pc-bridge/." "$DATA_HOME/kwin/scripts/end4-pc-bridge/"

echo "==> Installing bridge daemon"
install -d "$BIN_DIR"
BRIDGE_RS="$ROOT/kde/bridge-rs"
if command -v cargo >/dev/null 2>&1 && [[ -f "$BRIDGE_RS/Cargo.toml" ]]; then
    echo "    building the Rust daemon (release)"
    if CARGO_TARGET_DIR="$BRIDGE_RS/target" cargo build --release --manifest-path "$BRIDGE_RS/Cargo.toml"; then
        install -m 0755 "$BRIDGE_RS/target/release/end4-kwin-bridge" "$BIN_DIR/end4-kwin-bridge"
    else
        echo "    warning: Rust build failed, installing the Python daemon" >&2
        install -m 0755 "$ROOT/kde/bin/end4-kwin-bridge" "$BIN_DIR/end4-kwin-bridge"
    fi
else
    echo "    cargo not found, installing the Python daemon"
    install -m 0755 "$ROOT/kde/bin/end4-kwin-bridge" "$BIN_DIR/end4-kwin-bridge"
fi

echo "==> Installing hyprctl compatibility shim"
# Delegates to /usr/bin/hyprctl on Hyprland sessions; emulates the API on KWin.
install -m 0755 "$ROOT/kde/bin/hyprctl" "$BIN_DIR/hyprctl"

echo "==> Installing colour picker helper"
install -m 0755 "$ROOT/kde/bin/end4-color-pick" "$BIN_DIR/end4-color-pick"

echo "==> Installing Plasma settings helper"
install -m 0755 "$ROOT/kde/bin/end4-plasma-settings" "$BIN_DIR/end4-plasma-settings"

echo "==> Installing window preview helper"
install -m 0755 "$ROOT/kde/bin/end4-window-capture" "$BIN_DIR/end4-window-capture"

echo "==> Installing screenshot helpers"
# grim does not work on KWin; these use org.kde.KWin.ScreenShot2 instead.
install -m 0755 "$ROOT/kde/bin/end4-screenshot-capture" "$BIN_DIR/end4-screenshot-capture"
install -m 0755 "$ROOT/kde/bin/end4-screenshot-action" "$BIN_DIR/end4-screenshot-action"

echo "==> Enabling bridge script in KWin"
kwriteconfig6 --file kwinrc --group Plugins --key end4-pc-bridgeEnabled true
qdbus6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true

echo "==> Installing user service"
install -d "$CONFIG_HOME/systemd/user"
cat > "$CONFIG_HOME/systemd/user/end4-kwin-bridge.service" <<'EOF'
[Unit]
Description=end4-pC KWin bridge for Quickshell
PartOf=graphical-session.target

[Service]
Type=simple
ExecStart=%h/.local/bin/end4-kwin-bridge daemon
Restart=on-failure
RestartSec=2

[Install]
WantedBy=graphical-session.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now end4-kwin-bridge.service

echo "==> Installing clipboard history watcher"
if command -v cliphist >/dev/null && command -v wl-paste >/dev/null; then
    cat > "$CONFIG_HOME/systemd/user/end4-clipboard-watch.service" <<'EOF'
[Unit]
Description=end4-pC clipboard history watcher (cliphist)
PartOf=graphical-session.target
After=graphical-session.target

[Service]
Type=simple
ExecStart=/usr/bin/wl-paste --watch /usr/bin/cliphist store
Restart=always
RestartSec=2

[Install]
WantedBy=graphical-session.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now end4-clipboard-watch.service
else
    echo "    cliphist/wl-clipboard not found; skipping clipboard watcher"
fi

echo "==> Skipping plasmashell in the end4 session"
install -d "$CONFIG_HOME/systemd/user/plasma-plasmashell.service.d"
install -m 0644 "$ROOT/kde/systemd/user/plasma-plasmashell.service.d/end4-session.conf" \
    "$CONFIG_HOME/systemd/user/plasma-plasmashell.service.d/end4-session.conf"

echo "==> Keeping launched apps alive across shell restarts"
# The autostart generator names the shell unit with the literal systemd escape
# sequence "\x2d" for the dash in end4-pC, so the drop-in directory must match it.
install -d "$CONFIG_HOME/systemd/user/app-end4\\x2dpC@autostart.service.d"
install -m 0644 "$ROOT/kde/systemd/user/app-end4\\x2dpC@autostart.service.d/killmode.conf" \
    "$CONFIG_HOME/systemd/user/app-end4\\x2dpC@autostart.service.d/killmode.conf"
systemctl --user daemon-reload

echo "==> Installing dedicated session entry"
install -m 0755 "$ROOT/kde/bin/end4-session" "$BIN_DIR/end4-session"
install -d "$DATA_HOME/wayland-sessions"
cat > "$DATA_HOME/wayland-sessions/end4-pC.desktop" <<EOF
[Desktop Entry]
Name=end4-pC (KWin)
Comment=Plasma Wayland session with the end4-pC Quickshell instead of plasmashell
Exec=/usr/lib/plasma-dbus-run-session-if-needed $BIN_DIR/end4-session
TryExec=$BIN_DIR/end4-session
Type=Application
DesktopNames=KDE
EOF

echo "==> Installing login autostart"
# Makes end4 replace plasmashell in any Plasma session, even if the login
# manager does not list the dedicated session entry.
install -d "$CONFIG_HOME/autostart"
cat > "$CONFIG_HOME/autostart/end4-pC.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=end4-pC shell
Comment=Replace plasmashell with the end4-pC Quickshell
Exec=$BIN_DIR/end4-session --shell-only
OnlyShowIn=KDE;
X-GNOME-Autostart-enabled=true
EOF

echo "==> Linking Quickshell config"
install -d "$CONFIG_HOME/quickshell"
ln -sfn "$ROOT/shell" "$CONFIG_HOME/quickshell/end4-pC"

echo "Done. Log out and pick \"end4-pC (KWin)\" in the login screen."
echo "Inside an existing Plasma session: kde/plasma-shell-toggle.sh off && qs -c end4-pC"
