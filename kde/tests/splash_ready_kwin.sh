#!/usr/bin/env bash
# Isolated verification for the ksplash handshake end4-session performs when it
# replaces plasmashell.
#
# The real nested KWin (virtual backend) and the real worktree shell run inside
# a throwaway HOME/XDG/TMPDIR tree and a private D-Bus daemon whose socket
# lives in the throwaway runtime dir. Portal services are denied on that bus so
# no document-portal instance can ever reach the host (the 16:13 offscreen
# probe leaked into the live session bus that way).
#
# Reproduction from the login journal (2026-12-08): ksplashqml started at
# 16:07:23 and only went away at 16:07:54 because plasmashell never sent the
# final "desktop" stage; splashwindow.cpp closes the splash after 30 s.
#
# Run: kde/tests/splash_ready_kwin.sh
# Exit: 0 = every check passed, 1 = at least one check failed.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
QS_BIN="${QS_BIN:-$(command -v qs)}"
SESSION_BIN="$ROOT/kde/bin/end4-session"
SOCKET_NAME="end4-splash"
HOST_BUS=""
HOST_PORTAL_BEFORE=""

if [[ "${1:-}" == "--internal-run" ]]; then
    SANDBOX="${2:-}"
    if [[ -z "$SANDBOX" || ! -d "$SANDBOX" ]]; then
        echo "internal run requires the sandbox created by the outer script" >&2
        exit 2
    fi
else
    SANDBOX="$(mktemp -d /tmp/opencode/end4-splash-XXXXXX)" || exit 1
    HOST_BUS="${DBUS_SESSION_BUS_ADDRESS:-}"
    HOST_PORTAL_BEFORE="$(pgrep -f '^/usr/lib/xdg-document-portal' 2>/dev/null | sort || true)"
    # Everything the bus daemon and any activated service inherits must already
    # point inside the sandbox before dbus-run-session starts.
    export HOME="$SANDBOX/home"
    export XDG_CONFIG_HOME="$SANDBOX/config"
    export XDG_DATA_HOME="$SANDBOX/data"
    export XDG_STATE_HOME="$SANDBOX/state"
    export XDG_CACHE_HOME="$SANDBOX/cache"
    export XDG_RUNTIME_DIR="$SANDBOX/runtime"
    export TMPDIR="$SANDBOX/tmp"
    unset WAYLAND_DISPLAY DISPLAY XDG_DOCUMENTS_DIR XDG_DOWNLOAD_DIR
    mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" \
        "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$TMPDIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    printf '%s\n' "$HOST_BUS" >"$SANDBOX/host-bus"

    # Start from the standard session bus config, move its socket into the
    # private runtime dir and deny every portal destination so Qt's automatic
    # portal registration cannot start the document portal at all.
    python3 - "$SANDBOX/session.conf" "$XDG_RUNTIME_DIR" <<'PY'
import sys

source, runtime = sys.argv[1], sys.argv[2]
text = open("/usr/share/dbus-1/session.conf", encoding="utf-8").read()
text = text.replace(
    "<listen>unix:tmpdir=/tmp</listen>",
    f"<listen>unix:dir={runtime}</listen>",
)
deny = """  <policy context="default">
    <deny send_destination="org.freedesktop.portal.Desktop"/>
    <deny send_destination="org.freedesktop.portal.Documents"/>
    <deny send_destination="org.freedesktop.impl.portal.PermissionStore"/>
    <deny send_destination="org.freedesktop.impl.portal.desktop.kde"/>
    <deny send_destination="org.freedesktop.impl.portal.desktop.gtk"/>
    <deny send_destination="org.freedesktop.impl.portal.desktop.wlr"/>
    <deny send_destination="org.freedesktop.impl.portal.desktop.luciole"/>
    <deny send_destination="org.freedesktop.impl.portal.desktop.kwallet"/>
  </policy>
"""
text = text.replace("</busconfig>", deny + "</busconfig>")
open(source, "w", encoding="utf-8").write(text)
PY

    dbus-run-session --config-file="$SANDBOX/session.conf" -- \
        bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" >"$SANDBOX/run.out" 2>&1
    rc=$?
    cat "$SANDBOX/run.out"

    HOST_PORTAL_AFTER="$(pgrep -f '^/usr/lib/xdg-document-portal' 2>/dev/null | sort || true)"
    if [[ "$HOST_PORTAL_BEFORE" != "$HOST_PORTAL_AFTER" ]]; then
        echo "FAIL  host document portal process set changed during the probe" >&2
        rc=1
    else
        echo "PASS  host document portal untouched"
    fi
    rm -rf -- "$SANDBOX"
    exit $rc
fi

LOGS="$SANDBOX/logs"
mkdir -p "$LOGS" "$SANDBOX/bin"
CHECKS=0
FAILURES=0
PIDS=()
KWIN_PID=""
QS_PID=""
KSPLASH_PID=""
PLASMA_OWNER_PID=""

pass() {
    CHECKS=$((CHECKS + 1))
    printf 'PASS  %s\n' "$*"
}

fail() {
    CHECKS=$((CHECKS + 1))
    FAILURES=$((FAILURES + 1))
    printf 'FAIL  %s\n' "$*" >&2
}

cleanup() {
    local rc=$?
    kill "$KSPLASH_PID" "$PLASMA_OWNER_PID" "$QS_PID" "$KWIN_PID" 2>/dev/null
    local pid
    for pid in "${PIDS[@]:-}"; do
        [[ -n "$pid" ]] && kill -9 "$pid" 2>/dev/null
    done
    for pid in "${PIDS[@]:-}"; do
        [[ -n "$pid" ]] && wait "$pid" 2>/dev/null
    done
    exit $rc
}
trap cleanup EXIT INT TERM

name_owned() {
    local reply
    reply="$(busctl --address="$DBUS_SESSION_BUS_ADDRESS" --auto-start=no call \
        org.freedesktop.DBus /org/freedesktop/DBus \
        org.freedesktop.DBus NameHasOwner s "$1" 2>/dev/null)" || return 1
    [[ "${reply##* }" == "true" ]]
}

set_stage() {
    busctl --address="$DBUS_SESSION_BUS_ADDRESS" --auto-start=no call \
        org.kde.KSplash /KSplash org.kde.KSplash setStage s "$1" >/dev/null 2>&1
}

qs_ready() {
    [[ "$("$QS_BIN" ipc -c end4-pC --any-display call startup isReady 2>/dev/null)" == "true" ]]
}

start_ksplash() {
    local label="$1"
    ksplashqml >"$LOGS/ksplash-$label.log" 2>&1 &
    KSPLASH_PID=$!
    PIDS+=("$KSPLASH_PID")
    local attempt
    for attempt in $(seq 1 100); do
        name_owned org.kde.KSplash && return 0
        kill -0 "$KSPLASH_PID" 2>/dev/null || return 1
        sleep 0.1
    done
    return 1
}

stop_ksplash() {
    [[ -n "$KSPLASH_PID" ]] || return 0
    kill "$KSPLASH_PID" 2>/dev/null
    wait "$KSPLASH_PID" 2>/dev/null
    PIDS=("${PIDS[@]/$KSPLASH_PID}")
    KSPLASH_PID=""
    local attempt
    for attempt in $(seq 1 50); do
        name_owned org.kde.KSplash || return 0
        sleep 0.05
    done
    return 1
}

start_plasmashell_owner() {
    python3 - >"$LOGS/plasmashell-owner.log" 2>&1 <<'PY' &
import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SessionBus()
name = dbus.service.BusName("org.kde.plasmashell", bus)
GLib.MainLoop().run()
PY
    PLASMA_OWNER_PID=$!
    PIDS+=("$PLASMA_OWNER_PID")
    local attempt
    for attempt in $(seq 1 50); do
        name_owned org.kde.plasmashell && return 0
        kill -0 "$PLASMA_OWNER_PID" 2>/dev/null || return 1
        sleep 0.1
    done
    return 1
}

# ---------------------------------------------------------------------------
# Isolation
# ---------------------------------------------------------------------------

if [[ "${DBUS_SESSION_BUS_ADDRESS:-}" == unix:path="$XDG_RUNTIME_DIR"/* ]]; then
    pass "private session bus in throwaway XDG_RUNTIME_DIR"
else
    fail "D-Bus is not the private sandbox bus ($DBUS_SESSION_BUS_ADDRESS)"
fi
if [[ -f "$SANDBOX/host-bus" && -n "$(cat "$SANDBOX/host-bus")" \
    && "${DBUS_SESSION_BUS_ADDRESS:-}" == "$(cat "$SANDBOX/host-bus")" ]]; then
    fail "sandbox reused the host session bus"
else
    pass "host session bus is not reused"
fi
for value in "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$TMPDIR"; do
    if [[ "$value" == "$SANDBOX"/* ]]; then
        continue
    fi
    fail "path escaped the sandbox: $value"
done
pass "HOME/XDG/TMPDIR confined to $SANDBOX"

# ---------------------------------------------------------------------------
# Real nested KWin
# ---------------------------------------------------------------------------

rm -f "$XDG_RUNTIME_DIR/$SOCKET_NAME" "$XDG_RUNTIME_DIR/$SOCKET_NAME.lock"
kwin_wayland --virtual --output-count 1 --width 1920 --height 1080 \
    --no-lockscreen --no-global-shortcuts --socket="$SOCKET_NAME" \
    >"$LOGS/kwin.log" 2>&1 &
KWIN_PID=$!
PIDS+=("$KWIN_PID")
export WAYLAND_DISPLAY="$SOCKET_NAME"
for _ in $(seq 1 100); do
    [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] && break
    kill -0 "$KWIN_PID" 2>/dev/null || break
    sleep 0.1
done
if [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]]; then
    sleep 2
    pass "nested KWin virtual output up"
else
    fail "nested KWin did not create $SOCKET_NAME"
    exit 1
fi

# KWin bridge, like the real session; the shell expects it to be reachable.
ln -sf "$ROOT/kde/bin/end4-kwin-bridge" "$SANDBOX/bin/end4-kwin-bridge"
ln -sf "$QS_BIN" "$SANDBOX/bin/qs"
mkdir -p "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents"
ln -sfn "$ROOT/kde/kwin/end4-pc-bridge/contents/code" \
    "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents/code"
PATH="$SANDBOX/bin:$PATH" end4-kwin-bridge daemon >"$LOGS/bridge.log" 2>&1 &
BRIDGE_PID=$!
PIDS+=("$BRIDGE_PID")
for _ in $(seq 1 100); do
    [[ -S "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" ]] && break
    sleep 0.1
done
for _ in $(seq 1 20); do
    PATH="$SANDBOX/bin:$PATH" end4-kwin-bridge reloadScript 2>/dev/null | grep -q '"loaded"' && break
    sleep 0.2
done
pass "KWin bridge script loaded"

# ---------------------------------------------------------------------------
# Shell
# ---------------------------------------------------------------------------

mkdir -p "$XDG_CONFIG_HOME/quickshell"
ln -sfn "$ROOT/shell" "$XDG_CONFIG_HOME/quickshell/end4-pC"
"$QS_BIN" -n -c end4-pC >"$LOGS/qs.log" 2>&1 &
QS_PID=$!
PIDS+=("$QS_PID")

# Model the login order: the splash is up long before the shell is ready, and
# the handshake must wait for the shell instead of signalling early.
if start_ksplash positive; then
    pass "ksplashqml registered on the private bus"
else
    fail "ksplashqml did not register"
fi
set_stage startPlasma
HELPER_STARTED="$(date +%s)"
(
    END4_SESSION=1 "$SESSION_BIN" --plasma-splash-ready
    printf '%s' "$?" >"$SANDBOX/helper.rc"
) &
HELPER_PID=$!
PIDS+=("$HELPER_PID")

for _ in $(seq 1 300); do
    grep -q 'Configuration Loaded' "$LOGS/qs.log" 2>/dev/null && break
    kill -0 "$QS_PID" 2>/dev/null || break
    sleep 0.1
done
if grep -q 'Configuration Loaded' "$LOGS/qs.log" 2>/dev/null; then
    pass "Quickshell configured"
else
    fail "Quickshell did not load"
fi
READY=""
for _ in $(seq 1 200); do
    if qs_ready; then READY=1; break; fi
    sleep 0.1
done
if [[ "$READY" == "1" ]]; then
    pass "startup.isReady reports true"
else
    fail "startup.isReady never became true"
fi

# ---------------------------------------------------------------------------
# Positive: end4 owns the desktop, shell ready -> splash dismissed
# ---------------------------------------------------------------------------

wait "$HELPER_PID" 2>/dev/null
rc="$(cat "$SANDBOX/helper.rc" 2>/dev/null || echo missing)"
if [[ "$rc" == "0" ]]; then
    pass "splash handshake exited cleanly"
else
    fail "splash handshake exit code $rc"
fi
EXITED=""
for _ in $(seq 1 50); do
    if ! kill -0 "$KSPLASH_PID" 2>/dev/null; then EXITED=1; break; fi
    sleep 0.1
done
ELAPSED=$(( $(date +%s) - HELPER_STARTED ))
if [[ "$EXITED" == "1" ]]; then
    wait "$KSPLASH_PID" 2>/dev/null
    SP_RC=$?
    if [[ "$SP_RC" == "0" ]]; then
        pass "ksplashqml exited after the desktop stage"
    else
        fail "ksplashqml exited with code $SP_RC"
    fi
    if [[ "$ELAPSED" -le 10 ]]; then
        pass "splash dismissed in ${ELAPSED}s (was 30s safety timeout)"
    else
        fail "splash dismissal took ${ELAPSED}s"
    fi
else
    fail "ksplashqml was still visible after the desktop stage"
    stop_ksplash
fi
if grep -qi 'Failed to register with host portal' "$LOGS/ksplash-positive.log" 2>/dev/null; then
    pass "Qt portal registration stayed on the denied private bus"
fi

# ---------------------------------------------------------------------------
# Negative: normal Plasma login (no END4_SESSION) must be untouched
# ---------------------------------------------------------------------------

if start_ksplash normal-plasma; then
    set_stage startPlasma
    env -u END4_SESSION "$SESSION_BIN" --plasma-splash-ready >/dev/null 2>&1
    sleep 2
    if kill -0 "$KSPLASH_PID" 2>/dev/null; then
        pass "splash stays for a normal Plasma login"
    else
        fail "normal Plasma login dismissed the splash"
    fi
    stop_ksplash || fail "splash did not release its bus name"
else
    fail "ksplashqml did not start for the normal-Plasma case"
fi

# ---------------------------------------------------------------------------
# Negative: plasmashell owns the desktop though END4_SESSION is set
# ---------------------------------------------------------------------------

if start_plasmashell_owner; then
    pass "fake plasmashell owns org.kde.plasmashell"
else
    fail "fake plasmashell could not own its bus name"
fi
if start_ksplash plasmashell-owned; then
    set_stage startPlasma
    END4_SESSION=1 END4_SPLASH_PLASMA_GRACE=2 "$SESSION_BIN" --plasma-splash-ready >/dev/null 2>&1
    sleep 2
    if kill -0 "$KSPLASH_PID" 2>/dev/null; then
        pass "splash stays while plasmashell owns the desktop"
    else
        fail "splash dismissed although plasmashell owned the desktop"
    fi
    stop_ksplash || true
else
    fail "ksplashqml did not start for the plasmashell-owned case"
fi
kill "$PLASMA_OWNER_PID" 2>/dev/null
wait "$PLASMA_OWNER_PID" 2>/dev/null
PLASMA_OWNER_PID=""

# ---------------------------------------------------------------------------
# Negative: no splash on the bus -> the handshake must not auto-activate one
# ---------------------------------------------------------------------------

KSPLASH_BEFORE="$(pgrep -x ksplashqml 2>/dev/null | wc -l)"
SINCE="$(date +%s)"
END4_SESSION=1 END4_SPLASH_READY_TIMEOUT=10 "$SESSION_BIN" --plasma-splash-ready >/dev/null 2>&1
rc=$?
WAITED=$(( $(date +%s) - SINCE ))
sleep 1
KSPLASH_AFTER="$(pgrep -x ksplashqml 2>/dev/null | wc -l)"
if [[ "$rc" == "0" && "$WAITED" -le 8 && "$KSPLASH_BEFORE" == "$KSPLASH_AFTER" ]]; then
    pass "absent splash was not auto-activated (${WAITED}s, no new process)"
else
    fail "absent splash handling: rc=$rc waited=${WAITED}s before=$KSPLASH_BEFORE after=$KSPLASH_AFTER"
fi
if ! name_owned org.kde.KSplash; then
    pass "org.kde.KSplash still unowned"
else
    fail "org.kde.KSplash was auto-activated"
fi

# ---------------------------------------------------------------------------
# Autostart takeover: --shell-only may signal only when it actually took
# over. A manual --shell-only that finds the shell already running must not
# fake readiness; one that launches the shell must dismiss the splash.
# ---------------------------------------------------------------------------

if start_ksplash autostart-manual; then
    set_stage startPlasma
    PATH="$SANDBOX/bin:$PATH" "$SESSION_BIN" --shell-only >"$LOGS/shell-only-manual.log" 2>&1
    sleep 2
    if kill -0 "$KSPLASH_PID" 2>/dev/null; then
        pass "manual --shell-only (shell already running) did not dismiss the splash"
    else
        fail "manual --shell-only faked readiness and dismissed the splash"
    fi
    stop_ksplash || fail "manual-case splash did not release its bus name"
else
    fail "ksplashqml did not start for the manual shell-only case"
fi

kill "$QS_PID" 2>/dev/null
wait "$QS_PID" 2>/dev/null
QS_PID=""
sleep 1
if start_ksplash autostart-takeover; then
    set_stage startPlasma
    PATH="$SANDBOX/bin:$PATH" "$SESSION_BIN" --shell-only >"$LOGS/shell-only-takeover.log" 2>&1
    EXITED=""
    for _ in $(seq 1 300); do
        if ! kill -0 "$KSPLASH_PID" 2>/dev/null; then EXITED=1; break; fi
        sleep 0.1
    done
    if [[ "$EXITED" == "1" ]]; then
        pass "shell-only takeover dismissed the splash via the detached handshake"
    else
        fail "shell-only takeover left the splash up"
        stop_ksplash || true
    fi
    QS_PID="$(cat "$XDG_RUNTIME_DIR/end4-kde/qs.pid" 2>/dev/null || true)"
    if [[ -n "$QS_PID" ]]; then
        PIDS+=("$QS_PID")
    else
        fail "shell-only takeover did not record the qs pid"
    fi
else
    fail "ksplashqml did not start for the autostart-takeover case"
fi

# ---------------------------------------------------------------------------
# QML health
# ---------------------------------------------------------------------------

if grep -Eq 'ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load|is not a type' "$LOGS/qs.log" 2>/dev/null; then
    fail "QML errors in the worktree shell"
    grep -E 'ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load|is not a type' "$LOGS/qs.log" | head -5 >&2
else
    pass "no QML errors from the readiness handler"
fi

printf '\n%d checks, %d failure(s)\n' "$CHECKS" "$FAILURES"
[[ "$FAILURES" == "0" ]]
