#!/usr/bin/env bash
# Real GUI install -> use -> uninstall on an isolated nested KWin.
#
# The PyQt6 wizard runs on a virtual KWin inside a throw-away dbus session,
# with a private HOME/XDG tree and a recording ``systemctl`` stub. The systemd
# user manager is intentionally *not* touched: every unit/enable/start/stop
# command resolves through the stub, while KWin, kwriteconfig6, qdbus6 and the
# installed Quickshell/bridge files are real. That keeps the check hermetic and
# still exercises the full GUI transaction:
#
#   1. install from the wizard -> autostart entry, no dedicated login session,
#      plasmashell stop command, Quickshell started by the installed
#      end4-session, shell reports startup readiness;
#   2. uninstall from the wizard -> Quickshell stops, plasmashell start command,
#      managed files restored/removed, plugin key disabled.
#
# This is a controlled-stub validation. An actual normal Arch VM login (real
# systemd user manager, real Plasma session, re-login persistence) is NOT
# covered here; see docs/OPEN-QUESTIONS.md / docs/PORT-STATUS.md.
#
# Run: kde/tests/installer_activation_gui.sh
# Exit: 0 = every check passed, 1 = at least one check failed.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOCKET_NAME="end4-installer-activate"
PROBE="$ROOT/kde/tests/gui_offscreen_probe.py"
GUI_LOG_PATTERN='Traceback|qt\.qpa\.plugin|Fatal Python error|Segmentation fault|QThread: Destroyed while thread is still running|Cannot load library'

if [[ "${1:-}" == "--internal-run" ]]; then
    SANDBOX_ARG="${2:-}"
    SANDBOX_REAL="$(readlink -f -- "$SANDBOX_ARG" 2>/dev/null || true)"
    if [[ -z "$SANDBOX_REAL" || ! -d "$SANDBOX_REAL" || -L "$SANDBOX_ARG" ]]; then
        echo "internal run requires an existing non-symlink sandbox directory" >&2
        exit 2
    fi
    case "$SANDBOX_REAL" in
        /tmp/opencode/end4-activate-*) ;;
        *)
            echo "refusing --internal-run sandbox outside /tmp/opencode/end4-activate-*: $SANDBOX_REAL" >&2
            exit 2
            ;;
    esac
    SANDBOX="$SANDBOX_REAL"
else
    SANDBOX="$(mktemp -d /tmp/opencode/end4-activate-XXXXXX)" || exit 1
    cleanup_sandbox() {
        local rc=$?
        case "$SANDBOX" in
            /tmp/opencode/end4-activate-*) rm -rf -- "$SANDBOX" ;;
        esac
        exit $rc
    }
    trap cleanup_sandbox EXIT INT TERM
    export HOME="$SANDBOX/home"
    export XDG_CONFIG_HOME="$SANDBOX/config"
    export XDG_DATA_HOME="$SANDBOX/data"
    export XDG_STATE_HOME="$SANDBOX/state"
    export XDG_CACHE_HOME="$SANDBOX/cache"
    export XDG_RUNTIME_DIR="$SANDBOX/runtime"
    export DBUS_SYSTEM_BUS_ADDRESS="unix:path=/nonexistent"
    export NO_COLOR=1
    mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    # A session bus without service activation: no portal/applet/daemon from
    # the host can be started by a miss from the shell under test.
    cat >"$SANDBOX/dbus-session.conf" <<'EOF'
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <keep_umask/>
  <listen>unix:tmpdir=/tmp</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
EOF
    dbus-run-session --config-file="$SANDBOX/dbus-session.conf" -- bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" >"$SANDBOX/run.out" 2>&1
    rc=$?
    cat "$SANDBOX/run.out"
    exit $rc
fi

LOGS="$SANDBOX/logs"
mkdir -p "$LOGS"
export HOME="$SANDBOX/home"
export XDG_CONFIG_HOME="$SANDBOX/config"
export XDG_DATA_HOME="$SANDBOX/data"
export XDG_STATE_HOME="$SANDBOX/state"
export XDG_CACHE_HOME="$SANDBOX/cache"
export XDG_RUNTIME_DIR="$SANDBOX/runtime"
export DBUS_SYSTEM_BUS_ADDRESS="${DBUS_SYSTEM_BUS_ADDRESS:-unix:path=/nonexistent}"
export PATH="$SANDBOX/bin:$PATH"
printf 'NAME="Arch Linux"\nID=arch\n' > "$SANDBOX/os-release"
export END4_INSTALLER_OS_RELEASE="$SANDBOX/os-release"
export QT_QPA_PLATFORM=wayland
export QT_QPA_PLATFORMTHEME=kde
export QT_NO_XDG_DESKTOP_PORTAL=1
export NO_AT_BRIDGE=1
export XDG_CURRENT_DESKTOP=KDE
export PYTHONPATH="$ROOT"
export NO_COLOR=1
unset WAYLAND_DISPLAY
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$SANDBOX/bin"
chmod 700 "$XDG_RUNTIME_DIR"

COMMAND_LOG="$LOGS/systemctl.log"
: >"$COMMAND_LOG"
cat >"$SANDBOX/bin/systemctl" <<EOF
#!/usr/bin/env bash
printf 'systemctl %s\\n' "\$*" >> "$COMMAND_LOG"
case "\$*" in
    *is-active*) exit 3 ;;
    *) exit 0 ;;
esac
EOF
chmod 755 "$SANDBOX/bin/systemctl"

QS_LOG="$LOGS/qs.log"
QS_BIN="${QS_BIN:-$(command -v qs)}"
: >"$QS_LOG"
cat >"$SANDBOX/bin/qs" <<EOF
#!/usr/bin/env bash
printf 'qs %s\\n' "\$*" >> "$QS_LOG"
exec "$QS_BIN" "\$@"
EOF
chmod 755 "$SANDBOX/bin/qs"

CHECKS=0
FAILURES=0
PIDS=()
KWIN_PID=""
QS_PID=""

pass() {
    CHECKS=$((CHECKS + 1))
    printf 'PASS  %s\n' "$*"
}
fail() {
    CHECKS=$((CHECKS + 1))
    FAILURES=$((FAILURES + 1))
    printf 'FAIL  %s\n' "$*" >&2
}
check_true() {
    local label="$1" condition="$2"
    if [[ "$condition" == "1" ]]; then
        pass "$label"
    else
        fail "$label"
    fi
}
cleanup() {
    local rc=$?
    if [[ -z "$QS_PID" && -r "$XDG_RUNTIME_DIR/end4-kde/qs.pid" ]]; then
        QS_PID="$(cat "$XDG_RUNTIME_DIR/end4-kde/qs.pid" 2>/dev/null || true)"
        [[ -n "$QS_PID" ]] && PIDS+=("$QS_PID")
    fi
    for pid in "${PIDS[@]:-}"; do
        [[ -n "$pid" ]] && kill -9 "$pid" 2>/dev/null
    done
    for pid in "${PIDS[@]:-}"; do
        [[ -n "$pid" ]] && wait "$pid" 2>/dev/null
    done
    exit $rc
}
trap cleanup EXIT INT TERM

# Refuse to run against the caller's live bus or user manager.
case "${DBUS_SESSION_BUS_ADDRESS:-}" in
    ""|*"/run/user/$(id -u)/bus"*)
        echo "refusing to run without a private session bus: ${DBUS_SESSION_BUS_ADDRESS:-unset}" >&2
        exit 1
        ;;
esac

start_kwin() {
    rm -f "$XDG_RUNTIME_DIR/$SOCKET_NAME" "$XDG_RUNTIME_DIR/$SOCKET_NAME.lock"
    kwin_wayland --virtual --width 1600 --height 1000 \
        --no-lockscreen --no-global-shortcuts --socket="$SOCKET_NAME" \
        >"$LOGS/kwin.log" 2>&1 &
    KWIN_PID=$!
    PIDS+=("$KWIN_PID")
    export WAYLAND_DISPLAY="$SOCKET_NAME"
    local attempt
    for attempt in $(seq 1 150); do
        [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] && break
        kill -0 "$KWIN_PID" 2>/dev/null || break
        sleep 0.1
    done
    if [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]]; then
        sleep 1
        pass "nested KWin started (wayland socket $SOCKET_NAME)"
    else
        fail "nested KWin did not create $SOCKET_NAME"
        return 1
    fi
    if qdbus6 org.kde.KWin /KWin org.kde.KWin.currentDesktop >/dev/null 2>&1; then
        pass "nested KWin owns org.kde.KWin on the private bus"
    else
        fail "nested KWin is not reachable on the private bus"
    fi
}

run_probe() {
    local action="$1" timeout_s="$2"
    local config="$LOGS/probe-$action.json"
    local output="$LOGS/probe-$action.out"
    python3 - "$action" "$config" "$timeout_s" >"$output" <<'PY'
import json, os, sys
action, path, timeout = sys.argv[1], sys.argv[2], float(sys.argv[3])
config = {
    "root": os.environ["END4_TEST_ROOT"],
    "home": os.environ["HOME"],
    "config_home": os.environ["XDG_CONFIG_HOME"],
    "data_home": os.environ["XDG_DATA_HOME"],
    "state_home": os.environ["XDG_STATE_HOME"],
    "bin_dir": os.path.join(os.environ["HOME"], ".local", "bin"),
    "cache_home": os.environ["XDG_CACHE_HOME"],
    "runtime_dir": os.environ["XDG_RUNTIME_DIR"],
    "wayland_display": os.environ["WAYLAND_DISPLAY"],
    "session_bus": os.environ["DBUS_SESSION_BUS_ADDRESS"],
    "os_release": os.environ.get("END4_INSTALLER_OS_RELEASE", "/etc/os-release"),
    "path": os.environ["PATH"],
    "smoke_path": os.path.join(os.path.dirname(path), "smoke.json"),
    "action": action,
    "timeout": timeout,
}
open(path, "w", encoding="utf-8").write(json.dumps(config))
PY
    timeout 300 python3 "$PROBE" <"$config" >"$output" 2>"$LOGS/probe-$action.err"
    local rc=$?
    if [[ "$rc" == "0" ]]; then
        pass "wizard $action exited cleanly"
    else
        fail "wizard $action exited with status $rc"
    fi
    if grep -Eq "$GUI_LOG_PATTERN" "$LOGS/probe-$action.err" 2>/dev/null; then
        fail "wizard $action stderr contains Qt/Python errors"
        grep -E "$GUI_LOG_PATTERN" "$LOGS/probe-$action.err" | head -5 >&2
    else
        pass "wizard $action stderr is clean"
    fi
    if python3 - "$output" "$action" <<'PY'
import json, sys
payload = json.load(open(sys.argv[1], encoding="utf-8"))
action = sys.argv[2]
print(json.dumps(payload, indent=2, sort_keys=True))
raise SystemExit(0 if payload.get("ok") is True and payload.get("action") == action else 1)
PY
    then
        pass "wizard $action transaction completed"
    else
        fail "wizard $action transaction failed (report above)"
    fi
}

wait_for_shell() {
    local pid_file="$XDG_RUNTIME_DIR/end4-kde/qs.pid"
    local log="$XDG_STATE_HOME/quickshell/end4-session.log"
    local attempt
    for attempt in $(seq 1 300); do
        if [[ -r "$pid_file" ]]; then
            QS_PID="$(cat "$pid_file" 2>/dev/null || true)"
            if [[ -n "$QS_PID" ]] && kill -0 "$QS_PID" 2>/dev/null; then
                break
            fi
        fi
        sleep 0.1
    done
    if [[ -n "$QS_PID" ]] && kill -0 "$QS_PID" 2>/dev/null; then
        pass "install started Quickshell (pid $QS_PID)"
    else
        fail "install did not start Quickshell"
        return 1
    fi
    local cmdline
    cmdline="$(tr '\0' ' ' <"/proc/$QS_PID/cmdline" 2>/dev/null || true)"
    case "$cmdline" in
        *"-c end4-pC"*) pass "Quickshell runs the installed end4-pC config" ;;
        *) fail "unexpected Quickshell command line: $cmdline" ;;
    esac
    for attempt in $(seq 1 300); do
        grep -q 'Configuration Loaded' "$log" 2>/dev/null && break
        kill -0 "$QS_PID" 2>/dev/null || break
        sleep 0.1
    done
    check_true "Quickshell reached 'Configuration Loaded'" "$([[ -s "$log" ]] && grep -q 'Configuration Loaded' "$log" && echo 1 || echo 0)"
    if grep -Eq 'ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load' "$log" 2>/dev/null; then
        fail "Quickshell log contains QML errors"
        grep -E 'ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load' "$log" | head -5 >&2
    else
        pass "Quickshell log is free of QML errors"
    fi
    local attempt ready=0
    for attempt in $(seq 1 150); do
        if "$(command -v qs)" ipc --pid "$QS_PID" call startup isReady 2>/dev/null | grep -qx true; then
            ready=1
            break
        fi
        sleep 0.1
    done
    check_true "shell runtime is ready (IPC startup.isReady)" "$ready"
}

verify_installed_state() {
    local env_root="$HOME"
    check_true "autostart entry installed" "$([[ -f "$XDG_CONFIG_HOME/autostart/end4-pC.desktop" ]] && echo 1 || echo 0)"
    check_true "no dedicated login session entry" "$([[ ! -e "$XDG_DATA_HOME/wayland-sessions/end4-pC.desktop" ]] && echo 1 || echo 0)"
    check_true "no plasmashell suppression drop-in" "$([[ ! -e "$XDG_CONFIG_HOME/systemd/user/plasma-plasmashell.service.d/end4-session.conf" ]] && echo 1 || echo 0)"
    check_true "session entrypoint installed" "$([[ -x "$env_root/.local/bin/end4-session" ]] && echo 1 || echo 0)"
    check_true "Quickshell config symlink points at the checkout" "$([[ "$(readlink "$XDG_CONFIG_HOME/quickshell/end4-pC")" == "$ROOT/shell" ]] && echo 1 || echo 0)"
    check_true "autostart runs end4-session --shell-only" "$(grep -q "Exec=$env_root/.local/bin/end4-session --shell-only" "$XDG_CONFIG_HOME/autostart/end4-pC.desktop" && echo 1 || echo 0)"
    local manifest
    manifest="$(find "$XDG_STATE_HOME/end4-installer/backups" -name manifest.json -type f | sort | tail -1)"
    if [[ -n "$manifest" ]] && python3 - "$manifest" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
ok = data.get("completed") is True and data.get("mode") == "install" and len(data.get("entries", [])) > 10
raise SystemExit(0 if ok else 1)
PY
    then
        pass "install manifest completed with tracked entries"
    else
        fail "install manifest is missing or incomplete"
    fi
    if grep -q -- '--user stop plasma-plasmashell.service' "$COMMAND_LOG"; then
        pass "install issued the plasmashell stop command"
    else
        fail "install did not stop plasmashell"
    fi
    if grep -q -- '--user set-environment END4_SESSION=1' "$COMMAND_LOG"; then
        pass "install marked the session for the shell"
    else
        fail "install did not mark the session"
    fi
}

verify_uninstalled_state() {
    check_true "autostart entry removed" "$([[ ! -e "$XDG_CONFIG_HOME/autostart/end4-pC.desktop" ]] && echo 1 || echo 0)"
    check_true "session entrypoint removed" "$([[ ! -e "$HOME/.local/bin/end4-session" ]] && echo 1 || echo 0)"
    check_true "Quickshell config link removed" "$([[ ! -e "$XDG_CONFIG_HOME/quickshell/end4-pC" ]] && echo 1 || echo 0)"
    local attempt
    for attempt in $(seq 1 100); do
        [[ -z "$QS_PID" || ! -e "/proc/$QS_PID" ]] && break
        sleep 0.1
    done
    check_true "Quickshell stopped" "$([[ -z "$QS_PID" || ! -e "/proc/$QS_PID" ]] && echo 1 || echo 0)"
    if grep -q -- '--user start plasma-plasmashell.service' "$COMMAND_LOG"; then
        pass "uninstall issued the plasmashell start command"
    else
        fail "uninstall did not restart plasmashell"
    fi
    if grep -q -- 'kill --any-display -c end4-pC' "$QS_LOG"; then
        pass "uninstall stopped the end4-pC shell"
    else
        fail "uninstall did not stop the end4-pC shell"
    fi
    if grep -q -- '--user unset-environment END4_SESSION' "$COMMAND_LOG"; then
        pass "uninstall dropped the legacy END4_SESSION marker"
    else
        fail "uninstall left the legacy END4_SESSION marker"
    fi
    local plugin
    plugin="$(kreadconfig6 --file kwinrc --group Plugins --key end4-pc-bridgeEnabled 2>/dev/null || true)"
    # The private kwinrc had no such key before install, so uninstall must
    # delete it again rather than leaving a "false" residue line.
    check_true "KWin bridge plugin key absent again after uninstall (got '$plugin')" "$([[ -z "$plugin" ]] && echo 1 || echo 0)"
    check_true "installer-created KWin script dir removed" "$([[ ! -e "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge" ]] && echo 1 || echo 0)"
    check_true "installer-created drop-in dir removed" "$([[ ! -e "$XDG_CONFIG_HOME/systemd/user/app-end4\x2dpC@autostart.service.d" ]] && echo 1 || echo 0)"
    local manifest
    manifest="$(find "$XDG_STATE_HOME/end4-installer/backups" -name manifest.json -type f | sort | tail -1)"
    if [[ -n "$manifest" ]] && python3 - "$manifest" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
ok = data.get("completed") is True and data.get("mode") == "uninstall"
raise SystemExit(0 if ok else 1)
PY
    then
        pass "uninstall manifest completed"
    else
        fail "uninstall manifest is missing or incomplete"
    fi
}

export END4_TEST_ROOT="$ROOT"
start_kwin || true
if [[ "$FAILURES" == "0" ]]; then
    run_probe install 240
    wait_for_shell || true
    verify_installed_state
    sleep 1
    run_probe uninstall 240
    sleep 0.5
    verify_uninstalled_state
fi

printf -- '---\n%d check(s), %d failure(s)\n' "$CHECKS" "$FAILURES"
if [[ "$FAILURES" == "0" ]]; then
    printf 'installer GUI activation/uninstall (private dbus + nested KWin, systemd stubbed): PASS\n'
    exit 0
fi
printf 'installer GUI activation/uninstall: FAIL\n' >&2
exit 1
