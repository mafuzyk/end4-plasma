#!/usr/bin/env bash
# Isolated login-ordering verification for the Rust end4-kwin-bridge daemon.
#
# At login the bridge starts before `kwin_wayland`, which owns
# `org.kde.kglobalaccel`. This probe starts the daemon FIRST, then a nested
# virtual KWin, and proves that:
#   * the Meta launcher action registers once the service appears;
#   * KGlobalAccel actually delivers the launcher to the bridge socket and the
#     Quickshell shell (no physical key injection needed: invokeShortcut drives
#     the same registered action);
#   * a KWin restart (new D-Bus owner) re-registers exactly once;
#   * a user-customised binding survives re-registration.
#
# Everything runs inside a private dbus-run-session with a temporary
# HOME/XDG tree under /tmp/opencode. Only PIDs started here are killed.
#
# Run: kde/tests/bridge_login_order.sh
# Exit: 0 = every check passed, 1 = at least one check failed.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUST_BIN="$ROOT/kde/bridge-rs/target/release/end4-kwin-bridge"
QS_BIN="${QS_BIN:-$(command -v qs)}"
SOCKET_NAME="end4-bridge-login"
PROBE="$ROOT/kde/tests/bridge_socket_probe.py"
SANDBOX_PREFIX="/tmp/opencode/end4-bridge-login-"
LAUNCHER_META_KEY=268435488
LAUNCHER_CUSTOM_KEY=201326661 # Ctrl+Alt+E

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
    [[ -d "$SANDBOX" ]] || { echo "internal run needs the outer sandbox" >&2; exit 2; }
    case "${DBUS_SESSION_BUS_ADDRESS:-}" in
        unix:path=/tmp/*) ;;
        *)
            echo "internal run requires a private session bus" >&2
            exit 2
            ;;
    esac
    if [[ "${DBUS_SESSION_BUS_ADDRESS}" == "${END4_LOGIN_HOST_BUS:-}" ]]; then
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
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    export END4_LOGIN_HOST_BUS="${DBUS_SESSION_BUS_ADDRESS:-}"
    dbus-run-session -- bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" \
        >"$SANDBOX/login-order.out" 2>&1
    rc=$?
    cat "$SANDBOX/login-order.out"
    exit $rc
fi

LOGS="$SANDBOX/logs"
mkdir -p "$LOGS" "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" \
    "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$SANDBOX/bin"
chmod 700 "$XDG_RUNTIME_DIR"
mkdir -p "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents"
ln -sfn "$ROOT/kde/kwin/end4-pc-bridge/contents/code" \
    "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents/code"

CHECKS=0
FAILURES=0
PIDS=()
KWIN_PID=""
DAEMON_PID=""
QS_PID=""
PROBE_PID=""

pass() { CHECKS=$((CHECKS + 1)); printf 'PASS  %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL  %s\n' "$1"; }
check() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }

stop_pid() {
    local pid="$1"
    [[ -z "$pid" ]] && return 0
    kill -TERM "$pid" 2>/dev/null
    local attempt
    for attempt in $(seq 1 100); do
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
    stop_pid "$PROBE_PID"
    stop_pid "$QS_PID"
    stop_pid "$DAEMON_PID"
    stop_pid "$KWIN_PID"
}
trap cleanup EXIT INT TERM

kg_owner() {
    gdbus call --session --dest org.freedesktop.DBus \
        --object-path /org/freedesktop/DBus \
        --method org.freedesktop.DBus.GetNameOwner org.kde.kglobalaccel 2>/dev/null
}

launcher_keys() {
    # Prints the raw a(ai) reply for end4/launcher.
    gdbus call --session --dest org.kde.kglobalaccel --object-path /kglobalaccel \
        --method org.kde.KGlobalAccel.shortcutKeys \
        "['end4', 'launcher', 'end4-pC', 'Launcher']" 2>/dev/null
}

wait_launcher_keys() {
    local want="$1" limit="${2:-200}" i
    for i in $(seq 1 "$limit"); do
        if launcher_keys | grep -q "$want"; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

registered_count() {
    grep -c 'launcher shortcut registered on Super' "$LOGS/daemon.log" 2>/dev/null || true
}

start_kwin() {
    rm -f "$XDG_RUNTIME_DIR/$SOCKET_NAME" "$XDG_RUNTIME_DIR/$SOCKET_NAME.lock"
    kwin_wayland --virtual --output-count 1 --width 1920 --height 1080 \
        --no-lockscreen --socket="$SOCKET_NAME" \
        >>"$LOGS/kwin.log" 2>&1 &
    KWIN_PID=$!
    PIDS+=("$KWIN_PID")
    export WAYLAND_DISPLAY="$SOCKET_NAME"
    local attempt
    for attempt in $(seq 1 150); do
        [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] && return 0
        kill -0 "$KWIN_PID" 2>/dev/null || return 1
        sleep 0.1
    done
    return 1
}

stop_kwin() {
    local old_pid="$KWIN_PID"
    stop_pid "$old_pid"
    KWIN_PID=""
    local attempt
    for attempt in $(seq 1 100); do
        [[ -z "$(kg_owner)" ]] && return 0
        sleep 0.1
    done
    # A stuck name owner means the restart test cannot be trusted.
    return 1
}

start_daemon() {
    "$RUST_BIN" daemon >"$LOGS/daemon.log" 2>&1 &
    DAEMON_PID=$!
    PIDS+=("$DAEMON_PID")
    local attempt
    for attempt in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" ]] && return 0
        kill -0 "$DAEMON_PID" 2>/dev/null || return 1
        sleep 0.1
    done
    return 1
}

start_shell() {
    local log="$1"
    "$QS_BIN" -n -p "$ROOT/shell" >"$log" 2>&1 &
    QS_PID=$!
    PIDS+=("$QS_PID")
    local attempt
    for attempt in $(seq 1 400); do
        grep -q 'Configuration Loaded' "$log" 2>/dev/null && return 0
        kill -0 "$QS_PID" 2>/dev/null || return 1
        sleep 0.1
    done
    return 1
}

invoke_launcher() {
    gdbus call --session --dest org.kde.kglobalaccel --object-path /component/end4 \
        --method org.kde.kglobalaccel.Component.invokeShortcut launcher >/dev/null 2>&1
}

start_probe() {
    local log="$1"
    python3 "$PROBE" "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" "$log" 120 \
        >"$LOGS/probe.out" 2>&1 &
    PROBE_PID=$!
    PIDS+=("$PROBE_PID")
    sleep 0.5
}

launcher_frames() {
    grep -c '"type":"shortcut","name":"launcher"' "$1" 2>/dev/null || true
}

wait_frames() {
    local log="$1" want="$2" limit="${3:-100}" i
    for i in $(seq 1 "$limit"); do
        [[ "$(launcher_frames "$log")" -ge "$want" ]] && return 0
        sleep 0.1
    done
    return 1
}

# --- 1. Login order: bridge first, KWin afterwards ----------------------------

if [[ -n "$(kg_owner)" ]]; then
    fail "org.kde.kglobalaccel unexpectedly present before KWin"
else
    pass "org.kde.kglobalaccel absent before KWin (login ordering)"
fi

start_daemon || { echo "bridge daemon unavailable"; exit 1; }
pass "bridge daemon started and socket is ready before KWin"

# The one-shot regression printed ServiceUnknown and gave up here. The fix
# must not register (or fail permanently) before KWin exists, and must still be
# alive afterwards.
sleep 1
if launcher_keys | grep -q "$LAUNCHER_META_KEY"; then
    fail "launcher registered before KWin existed"
else
    pass "no registration before KWin exists (bridge keeps waiting)"
fi
kill -0 "$DAEMON_PID" 2>/dev/null \
    && pass "bridge stays alive while KGlobalAccel is absent" \
    || fail "bridge exited while KGlobalAccel was absent"

start_kwin || { echo "nested KWin unavailable"; exit 1; }
pass "nested KWin started after the bridge"

if wait_launcher_keys "$LAUNCHER_META_KEY" 200; then
    pass "late org.kde.kglobalaccel: launcher registered on Meta"
else
    fail "launcher was not registered after KWin appeared"
fi
[[ "$(registered_count)" == "1" ]] \
    && pass "launcher registered exactly once for the first owner" \
    || fail "expected 1 successful registration, saw $(registered_count)"

# --- 2. Real delivery: KGlobalAccel -> bridge -> Quickshell -------------------

start_shell "$LOGS/qs-first.log" \
    && pass "Quickshell reached 'Configuration Loaded' (KWin A)" \
    || fail "Quickshell did not load (KWin A)"

SOCKET_LOG="$LOGS/socket-first.jsonl"
start_probe "$SOCKET_LOG"

invoke_launcher
if wait_frames "$SOCKET_LOG" 1 100; then
    pass "KGlobalAccel launcher reached the bridge socket"
else
    fail "no launcher frame on the bridge socket after invokeShortcut"
fi

for _ in $(seq 1 100); do
    grep -q '\[KWinShortcuts\] launcher' "$LOGS/qs-first.log" 2>/dev/null && break
    sleep 0.1
done
grep -q '\[KWinShortcuts\] launcher' "$LOGS/qs-first.log" 2>/dev/null \
    && pass "Quickshell received the launcher shortcut (actual delivery)" \
    || fail "Quickshell did not receive the launcher shortcut"

# Two invocations separated past the 350 ms dedupe window must yield exactly
# two frames: a duplicated subscription would yield four.
sleep 0.5
invoke_launcher
wait_frames "$SOCKET_LOG" 2 100 >/dev/null 2>&1
sleep 0.5
[[ "$(launcher_frames "$SOCKET_LOG")" == "2" ]] \
    && pass "one launcher frame per invocation (no duplicate subscription)" \
    || fail "expected 2 launcher frames, saw $(launcher_frames "$SOCKET_LOG")"

# --- 3. KWin restart: owner replacement, user binding kept -------------------

stop_pid "$PROBE_PID"
PROBE_PID=""
stop_pid "$QS_PID"
QS_PID=""

# Simulate a user rebinding the launcher in System Settings. KConfig is only
# written while KWin (the previous owner) is stopped, so nothing rewrites it.
python3 - "$XDG_CONFIG_HOME/kglobalshortcutsrc" <<'PY'
import sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines()
section = None
replaced = False
for index, line in enumerate(lines):
    if line.startswith("["):
        section = line.strip()
    elif section == "[end4]" and line.startswith("launcher="):
        lines[index] = "launcher=Ctrl+Alt+E,none,Launcher"
        replaced = True
if not replaced:
    raise SystemExit("no [end4] launcher entry to replace")
open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
if [[ $? -eq 0 ]] && grep -q '^launcher=Ctrl+Alt+E' <(awk '/^\[end4\]/{seen=1;next} /^\[/{seen=0} seen' "$XDG_CONFIG_HOME/kglobalshortcutsrc"); then
    pass "user binding Ctrl+Alt+E written before the KWin restart"
else
    fail "could not write the user binding before the restart"
fi

if stop_kwin; then
    pass "KWin A stopped (KGlobalAccel owner released)"
else
    fail "KGlobalAccel name owner survived KWin A stop"
fi

start_kwin || { echo "second nested KWin unavailable"; exit 1; }
pass "KWin B started (owner replacement)"

if wait_launcher_keys "$LAUNCHER_CUSTOM_KEY" 200; then
    pass "owner replacement: bridge re-registered without wiping the user binding"
else
    fail "launcher action missing or user binding overwritten after KWin restart ($(launcher_keys))"
fi
if launcher_keys | grep -q "$LAUNCHER_META_KEY"; then
    fail "re-registration restored Meta over the user binding"
else
    pass "default Meta binding did not override the user binding"
fi
[[ "$(registered_count)" == "2" ]] \
    && pass "exactly one re-registration for the replacement owner (2 total)" \
    || fail "expected 2 successful registrations across owners, saw $(registered_count)"

start_shell "$LOGS/qs-second.log" \
    && pass "Quickshell reached 'Configuration Loaded' (KWin B)" \
    || fail "Quickshell did not load (KWin B)"

SOCKET_LOG="$LOGS/socket-second.jsonl"
start_probe "$SOCKET_LOG"
invoke_launcher
if wait_frames "$SOCKET_LOG" 1 100; then
    pass "shortcut delivery still works after owner replacement"
else
    fail "no launcher frame after owner replacement"
fi
for _ in $(seq 1 100); do
    grep -q '\[KWinShortcuts\] launcher' "$LOGS/qs-second.log" 2>/dev/null && break
    sleep 0.1
done
grep -q '\[KWinShortcuts\] launcher' "$LOGS/qs-second.log" 2>/dev/null \
    && pass "Quickshell received the launcher after owner replacement" \
    || fail "Quickshell lost the launcher after owner replacement"

# --- Summary -----------------------------------------------------------------

printf '\n%d checks, %d failures\n' "$CHECKS" "$FAILURES"
[[ "$FAILURES" -eq 0 ]] || exit 1
exit 0
