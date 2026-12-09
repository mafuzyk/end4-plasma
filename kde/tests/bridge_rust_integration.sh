#!/usr/bin/env bash
# Isolated virtual-monitor verification of the Rust end4-kwin-bridge daemon.
#
# Runs a throwaway nested KWin (virtual backend), the compiled Rust daemon, and
# the worktree Quickshell inside a private dbus-run-session with a temporary
# HOME/XDG tree under /tmp/opencode. Nothing outside the sandbox is touched and
# only PIDs started here are killed.
#
# Run: kde/tests/bridge_rust_integration.sh
# Exit: 0 = every check passed, 1 = at least one check failed.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUST_BIN="$ROOT/kde/bridge-rs/target/release/end4-kwin-bridge"
PY_BIN="$ROOT/kde/bin/end4-kwin-bridge"
QS_BIN="${QS_BIN:-$(command -v qs)}"
SOCKET_NAME="end4-bridge-rs"
PROBE="$ROOT/kde/tests/bridge_socket_probe.py"
REQUEST="$ROOT/kde/tests/bridge_request.py"
QML_ERROR_PATTERN='ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load|is not a type|Cannot assign'
SANDBOX_PREFIX="/tmp/opencode/end4-bridge-int-"

# Every isolated path is exported before `dbus-run-session`, so the private bus
# daemon is created inside the sandbox runtime dir and never touches the host.
prepare_sandbox_env() {
    export HOME="$SANDBOX/home"
    export XDG_CONFIG_HOME="$SANDBOX/config"
    export XDG_DATA_HOME="$SANDBOX/data"
    export XDG_STATE_HOME="$SANDBOX/state"
    export XDG_CACHE_HOME="$SANDBOX/cache"
    export XDG_RUNTIME_DIR="$SANDBOX/runtime"
    export PATH="$SANDBOX/bin:$PATH"
    export QT_QPA_PLATFORM=wayland
    export QT_QPA_PLATFORMTHEME=kde
    export XDG_CURRENT_DESKTOP=KDE
    export XDG_SESSION_DESKTOP=KDE
    export DESKTOP_SESSION=plasma
    export KDE_FULL_SESSION=true
    export NO_COLOR=1
    export DBUS_SYSTEM_BUS_ADDRESS="unix:path=/nonexistent"
    unset WAYLAND_DISPLAY
}

if [[ "${1:-}" == "--internal-run" ]]; then
    SANDBOX="${2:-}"
    case "$SANDBOX" in
        "$SANDBOX_PREFIX"*) ;;
        *)
            echo "internal run refuses sandbox outside $SANDBOX_PREFIX: '${SANDBOX:-}'" >&2
            exit 2
            ;;
    esac
    if [[ ! -d "$SANDBOX" ]]; then
        echo "internal run requires the sandbox created by the outer script" >&2
        exit 2
    fi
    case "${DBUS_SESSION_BUS_ADDRESS:-}" in
        unix:path=/tmp/*) ;;
        *)
            echo "internal run requires a private session bus, got '${DBUS_SESSION_BUS_ADDRESS:-none}'" >&2
            exit 2
            ;;
    esac
    if [[ "${DBUS_SESSION_BUS_ADDRESS}" == "${END4_BRIDGE_HOST_BUS:-}" ]]; then
        echo "refusing to reuse the host session bus" >&2
        exit 2
    fi
    prepare_sandbox_env
else
    if [[ ! -x "$RUST_BIN" ]]; then
        echo "missing $RUST_BIN; run: cargo build --release --manifest-path kde/bridge-rs/Cargo.toml" >&2
        exit 2
    fi
    SANDBOX="$(mktemp -d "${SANDBOX_PREFIX}XXXXXX")" || exit 1
    cleanup_sandbox() {
        local rc=$?
        if [[ "${KEEP_SANDBOX:-0}" == "1" ]]; then
            echo "sandbox kept at $SANDBOX" >&2
        else
            case "$SANDBOX" in
                "$SANDBOX_PREFIX"*) rm -rf -- "$SANDBOX" ;;
                *) echo "refusing to remove '${SANDBOX}'" >&2 ;;
            esac
        fi
        exit $rc
    }
    trap cleanup_sandbox EXIT INT TERM
    prepare_sandbox_env
    # dbus-run-session needs its runtime dir to exist before it starts.
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    export END4_BRIDGE_HOST_BUS="${DBUS_SESSION_BUS_ADDRESS:-}"
    dbus-run-session -- bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" >"$SANDBOX/integration.out" 2>&1
    rc=$?
    cat "$SANDBOX/integration.out"
    exit $rc
fi

LOGS="$SANDBOX/logs"
mkdir -p "$LOGS"

mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$SANDBOX/bin"
chmod 700 "$XDG_RUNTIME_DIR"
mkdir -p "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents"
ln -sfn "$ROOT/kde/kwin/end4-pc-bridge/contents/code" "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents/code"

CHECKS=0
FAILURES=0
PIDS=()
KWIN_PID=""
DAEMON_PID=""
QS_PID=""

pass() {
    CHECKS=$((CHECKS + 1))
    printf 'PASS  %s\n' "$1"
}

fail() {
    CHECKS=$((CHECKS + 1))
    FAILURES=$((FAILURES + 1))
    printf 'FAIL  %s\n' "$1"
}

check() {
    local label="$1"
    shift
    if "$@"; then pass "$label"; else fail "$label"; fi
}

stop_pid() {
    local pid="$1"
    [[ -z "$pid" ]] && return 0
    kill -TERM "$pid" 2>/dev/null
    local attempt
    for attempt in $(seq 1 50); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    local kept=()
    for other in "${PIDS[@]:-}"; do
        [[ "$other" != "$pid" ]] && kept+=("$other")
    done
    PIDS=("${kept[@]:-}")
}

cleanup() {
    stop_pid "$QS_PID"
    stop_pid "$PROBE_PID"
    stop_pid "$DAEMON_PID"
    stop_pid "$KWIN_PID"
}
trap cleanup EXIT INT TERM

start_kwin() {
    rm -f "$XDG_RUNTIME_DIR/$SOCKET_NAME" "$XDG_RUNTIME_DIR/$SOCKET_NAME.lock"
    kwin_wayland --virtual --output-count 1 --width 1920 --height 1080 \
        --no-lockscreen --no-global-shortcuts --socket="$SOCKET_NAME" \
        >"$LOGS/kwin.log" 2>&1 &
    KWIN_PID=$!
    PIDS+=("$KWIN_PID")
    export WAYLAND_DISPLAY="$SOCKET_NAME"
    local attempt
    for attempt in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] && break
        kill -0 "$KWIN_PID" 2>/dev/null || break
        sleep 0.1
    done
    if [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]]; then
        pass "nested KWin started (virtual, 1920x1080)"
        sleep 2
        return 0
    fi
    fail "nested KWin did not create $SOCKET_NAME"
    return 1
}

start_daemon() {
    local bin="$1" label="$2"
    "$bin" daemon >"$LOGS/daemon-$label.log" 2>&1 &
    DAEMON_PID=$!
    PIDS+=("$DAEMON_PID")
    local attempt
    for attempt in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" ]] && break
        kill -0 "$DAEMON_PID" 2>/dev/null || break
        sleep 0.1
    done
    if [[ -S "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" ]]; then
        pass "$label daemon socket ready"
        return 0
    fi
    fail "$label daemon socket missing"
    return 1
}

RELOAD_OUT=""
reload_script() {
    local label="$1"
    local attempt
    for attempt in $(seq 1 20); do
        # The CLI exits on the first state line, so the ack is read over a
        # long-lived socket instead (the CLI path is covered separately).
        RELOAD_OUT="$(python3 "$REQUEST" "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" '{"cmd":"reloadScript"}' 4 2>&1)"
        if grep -q '"loaded"' <<<"$RELOAD_OUT"; then
            pass "$label daemon loaded the KWin script and acked it"
            sleep 1
            return 0
        fi
        sleep 0.3
    done
    fail "$label daemon failed to load the KWin script (${RELOAD_OUT:-no reply})"
    return 1
}

connected_clients() {
    awk -v path="$XDG_RUNTIME_DIR/end4-kde/bridge.sock" \
        '$NF == path && $6 == "03" {count++} END {print count + 0}' /proc/net/unix
}

rss_kb() {
    local pid="$1"
    awk '/VmRSS:/ {print $2}' "/proc/$pid/status" 2>/dev/null
}

STATE_PATH="$XDG_RUNTIME_DIR/end4-kde/state.json"

# --- 1. Rust daemon against a real nested KWin --------------------------------

start_kwin || { echo "nested KWin unavailable"; exit 1; }
start_daemon "$RUST_BIN" rust || { echo "rust daemon unavailable"; exit 1; }

BUS_PID="$(busctl --user status org.end4.KWinBridge 2>/dev/null | awk -F= '/^PID=/ {print $2}')"
if [[ "$BUS_PID" == "$DAEMON_PID" ]]; then
    pass "Rust daemon owns org.end4.KWinBridge (PID $DAEMON_PID)"
else
    fail "org.end4.KWinBridge owner is '${BUS_PID:-none}', expected $DAEMON_PID"
fi

SOCKET_MODE="$(stat -c '%a' "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" 2>/dev/null)"
[[ "$SOCKET_MODE" == "600" ]] && pass "bridge socket mode is 0600" || fail "bridge socket mode is '${SOCKET_MODE:-missing}'"

LAUNCHER_CONFIG="$XDG_CONFIG_HOME/kglobalshortcutsrc"
for _ in $(seq 1 50); do
    grep -q '^\[end4\]' "$LAUNCHER_CONFIG" 2>/dev/null && break
    sleep 0.1
done
if awk '/^\[end4\]/{seen=1} seen && /^launcher=Meta/{found=1} END{exit !found}' "$LAUNCHER_CONFIG" 2>/dev/null; then
    pass "KGlobalAccel persisted the Meta launcher action (end4/launcher)"
else
    fail "KGlobalAccel has no end4/launcher action"
fi

PROBE_PID=""
"$RUST_BIN" ping >"$LOGS/rust-cli-ping.log" 2>&1
[[ $? -eq 0 ]] && pass "Rust CLI one-shot exits 0 against the daemon" || fail "Rust CLI one-shot failed"

reload_script Rust

if [[ -f "$STATE_PATH" ]]; then
    pass "KWin pushed a state snapshot to the Rust daemon"
else
    fail "no state.json after reloadScript"
fi

python3 - "$STATE_PATH" <<'PY' && pass "state is filtered, timestamp-free and non-empty"
import json
import sys

state = json.load(open(sys.argv[1]))
assert "timestamp" not in state, "timestamp leaked into the relayed state"
windows = state.get("windows")
assert isinstance(windows, list), "windows is not a list"
assert all(str(w.get("class", "")).lower() not in ("quickshell", "org.quickshell") for w in windows), "quickshell surface leaked"
assert len(state.get("desktops", [])) >= 1, "no desktops"
assert len(state.get("outputs", [])) >= 1, "no outputs"
assert state.get("activeDesktopIndex", 0) >= 1, "no active desktop"
PY
if [[ $? -ne 0 ]]; then
    fail "state payload check failed"
fi

# --- 2. Quickshell consumes the same socket -----------------------------------

python3 "$PROBE" "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" "$LOGS/socket.jsonl" 60 2>"$LOGS/probe.log" &
PROBE_PID=$!
PIDS+=("$PROBE_PID")
sleep 0.5
CONNECTIONS_BEFORE="$(connected_clients)"

"$QS_BIN" -n -p "$ROOT/shell" >"$LOGS/qs.log" 2>&1 &
QS_PID=$!
PIDS+=("$QS_PID")
for _ in $(seq 1 400); do
    grep -q 'Configuration Loaded' "$LOGS/qs.log" 2>/dev/null && break
    kill -0 "$QS_PID" 2>/dev/null || break
    sleep 0.1
done
grep -q 'Configuration Loaded' "$LOGS/qs.log" 2>/dev/null \
    && pass "Quickshell reached 'Configuration Loaded'" \
    || fail "Quickshell did not reach 'Configuration Loaded'"

for _ in $(seq 1 100); do
    CONNECTIONS_AFTER="$(connected_clients)"
    [[ "$CONNECTIONS_AFTER" -gt "$CONNECTIONS_BEFORE" ]] && break
    sleep 0.1
done
if [[ "${CONNECTIONS_AFTER:-0}" -gt "${CONNECTIONS_BEFORE:-0}" ]]; then
    pass "KWinBridge.qml connected to the Rust socket (${CONNECTIONS_BEFORE} -> ${CONNECTIONS_AFTER} clients)"
else
    fail "no new socket client after Quickshell start (${CONNECTIONS_BEFORE:-?} -> ${CONNECTIONS_AFTER:-?})"
fi

if grep -q '"type":"state"' "$LOGS/socket.jsonl" 2>/dev/null; then
    pass "Rust daemon broadcasts state on the QML socket"
else
    fail "no state broadcast observed on the socket"
fi

# --- 3. Real window action through the Rust daemon ---------------------------

alacritty -e sleep 30 >"$LOGS/alacritty.log" 2>&1 &
ALACRITTY_PID=$!
PIDS+=("$ALACRITTY_PID")

WINDOW_ID=""
for _ in $(seq 1 200); do
    WINDOW_ID="$(python3 - "$STATE_PATH" <<'PY' 2>/dev/null
import json
import sys

try:
    state = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for window in state.get("windows", []):
    if "alacritty" in str(window.get("class", "")).lower():
        print(window.get("id", ""))
        break
PY
)"
    [[ -n "$WINDOW_ID" ]] && break
    sleep 0.1
done

if [[ -n "$WINDOW_ID" ]]; then
    pass "real Wayland window appears in the relayed state (id $WINDOW_ID)"
else
    fail "no alacritty window in the relayed state"
fi

if [[ -n "$WINDOW_ID" ]]; then
    "$RUST_BIN" exec "{\"cmd\":\"focusWindow\",\"id\":\"$WINDOW_ID\"}" >"$LOGS/rust-focus.log" 2>&1
    focused=""
    for _ in $(seq 1 100); do
        focused="$(python3 - "$STATE_PATH" <<'PY' 2>/dev/null
import json
import sys

try:
    print(json.load(open(sys.argv[1])).get("activeWindowId", ""))
except Exception:
    pass
PY
)"
        [[ "$focused" == "$WINDOW_ID" ]] && break
        sleep 0.1
    done
    if [[ "$focused" == "$WINDOW_ID" ]]; then
        pass "exec focusWindow activated the real KWin window"
    else
        fail "exec focusWindow did not activate $WINDOW_ID (active: '${focused:-none}')"
    fi

    BEFORE="$(stat -c '%Y' "$STATE_PATH" 2>/dev/null)"
    "$RUST_BIN" exec "{\"cmd\":\"minimizeWindow\",\"id\":\"$WINDOW_ID\"}" >"$LOGS/rust-minimize.log" 2>&1
    minimized=""
    for _ in $(seq 1 100); do
        minimized="$(python3 - "$STATE_PATH" "$WINDOW_ID" <<'PY' 2>/dev/null
import json
import sys

try:
    state = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for window in state.get("windows", []):
    if window.get("id") == sys.argv[2]:
        print(str(window.get("minimized")).lower())
        break
PY
)"
        [[ "$minimized" == "true" ]] && break
        sleep 0.1
    done
    [[ "$minimized" == "true" ]] \
        && pass "exec minimizeWindow reached the KWin script" \
        || fail "exec minimizeWindow did not minimize the window"
    : "$BEFORE"
fi

SWITCH_OUT="$(python3 "$REQUEST" "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" '{"cmd":"switchDesktop","index":1}' 4 2>&1)"
if grep -q '"index":1' <<<"$SWITCH_OUT"; then
    pass "exec switchDesktop round-trips through org.kde.KWin"
else
    fail "exec switchDesktop did not ack: ${SWITCH_OUT:-empty}"
fi

if grep -Eq "$QML_ERROR_PATTERN" "$LOGS/qs.log" 2>/dev/null; then
    fail "Quickshell logged QML errors against the Rust daemon"
    grep -E "$QML_ERROR_PATTERN" "$LOGS/qs.log" | head -5 >&2
else
    pass "Quickshell logged no QML errors against the Rust daemon"
fi

if "$QS_BIN" ipc --pid "$QS_PID" call bar toggle >/dev/null 2>&1; then
    pass "shell IPC still responds with the Rust bridge"
    "$QS_BIN" ipc --pid "$QS_PID" call bar toggle >/dev/null 2>&1 || true
else
    fail "shell IPC did not respond"
fi

CLI_STATE="$("$RUST_BIN" state 2>&1)"
if grep -q '"type":"state"' <<<"$CLI_STATE"; then
    pass "end4-kwin-bridge state prints the cached snapshot from the real daemon"
else
    fail "end4-kwin-bridge state printed no snapshot: ${CLI_STATE:-empty}"
fi

RUST_RSS="$(rss_kb "$DAEMON_PID")"
pass "Rust daemon RSS: ${RUST_RSS:-0} kB"

# --- 4. Same sandbox, Python daemon, for the RSS comparison -------------------

stop_pid "$DAEMON_PID"
DAEMON_PID=""
start_daemon "$PY_BIN" python || { echo "python daemon unavailable"; exit 1; }
reload_script Python
python3 - "$STATE_PATH" <<'PY'
import json
import sys
import time

deadline = time.time() + 10
while time.time() < deadline:
    try:
        state = json.load(open(sys.argv[1]))
    except Exception:
        time.sleep(0.1)
        continue
    if state.get("windows") is not None:
        break
    time.sleep(0.1)
PY
PY_RSS="$(rss_kb "$DAEMON_PID")"
pass "Python daemon RSS: ${PY_RSS:-0} kB"

if [[ "$FAILURES" -ne 0 ]]; then
    echo "--- probe.log"; tail -20 "$LOGS/probe.log" 2>/dev/null
    echo "--- alacritty.log"; tail -20 "$LOGS/alacritty.log" 2>/dev/null
    echo "--- daemon-rust.log"; tail -20 "$LOGS/daemon-rust.log" 2>/dev/null
    echo "--- kwin.log (end4)"; grep -i "end4\|script" "$LOGS/kwin.log" | tail -10
fi

if [[ -n "$RUST_RSS" && -n "$PY_RSS" && "$RUST_RSS" -lt "$PY_RSS" ]]; then
    SAVED=$((PY_RSS - RUST_RSS))
    pass "Rust daemon uses ${SAVED} kB less RSS than Python (${RUST_RSS} vs ${PY_RSS})"
else
    fail "RSS comparison inconclusive (rust='${RUST_RSS:-?}' python='${PY_RSS:-?}')"
fi

# --- summary -----------------------------------------------------------------

echo
echo "checks: $CHECKS  failures: $FAILURES"
echo "rss: rust=${RUST_RSS:-?}kB python=${PY_RSS:-?}kB"
[[ "$FAILURES" -eq 0 ]]
