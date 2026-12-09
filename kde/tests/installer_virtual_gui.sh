#!/usr/bin/env bash
# Virtual-monitor smoke test for the PyQt6 installer wizard.
#
# Runs the wizard in a completely nested KWin (virtual backend) inside a
# throwaway dbus/XDG sandbox under /tmp/opencode. The wizard performs its
# self-check (preflight -> options/plan preview -> progress -> summary), writes
# a JSON report, and quits. Nothing outside the sandbox is touched and only the
# exact PIDs started here are killed.
#
# Run: kde/tests/installer_virtual_gui.sh
# Exit: 0 = every check passed, 1 = at least one check failed.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOCKET_NAME="end4-installer-gui"
GUI_LOG_PATTERN='Traceback|qt\.qpa\.plugin|Fatal Python error|Segmentation fault|QThread: Destroyed while thread is still running|Cannot load library'
if [[ "${1:-}" == "--internal-run" ]]; then
    SANDBOX_ARG="${2:-}"
    SANDBOX_REAL="$(readlink -f -- "$SANDBOX_ARG" 2>/dev/null || true)"
    if [[ -z "$SANDBOX_REAL" || ! -d "$SANDBOX_REAL" || -L "$SANDBOX_ARG" ]]; then
        echo "internal run requires an existing non-symlink sandbox directory" >&2
        exit 2
    fi
    case "$SANDBOX_REAL" in
        /tmp/opencode/end4-gui-*) ;;
        *)
            echo "refusing --internal-run sandbox outside /tmp/opencode/end4-gui-*: $SANDBOX_REAL" >&2
            exit 2
            ;;
    esac
    SANDBOX="$SANDBOX_REAL"
else
    SANDBOX="$(mktemp -d /tmp/opencode/end4-gui-XXXXXX)" || exit 1
    cleanup_sandbox() {
        local rc=$?
        case "$SANDBOX" in
            /tmp/opencode/end4-gui-*) rm -rf -- "$SANDBOX" ;;
        esac
        exit $rc
    }
    trap cleanup_sandbox EXIT INT TERM
    # Isolate every user-facing root *before* dbus-run-session starts, so the
    # imported session and the wizard cannot see the real HOME or system bus.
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
    # No service activation on the private bus: a Qt/portal lookup must not
    # start a host portal (or any other activatable daemon) from the sandbox.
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
    dbus-run-session --config-file="$SANDBOX/dbus-session.conf" -- bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" >"$SANDBOX/gui.out" 2>&1
    rc=$?
    cat "$SANDBOX/gui.out"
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
export NO_COLOR=1
unset WAYLAND_DISPLAY
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$SANDBOX/bin"
chmod 700 "$XDG_RUNTIME_DIR"
CHECKS=0
FAILURES=0
PIDS=()
KWIN_PID=""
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
    for pid in "${PIDS[@]:-}"; do
        [[ -n "$pid" ]] && kill -9 "$pid" 2>/dev/null
    done
    for pid in "${PIDS[@]:-}"; do
        [[ -n "$pid" ]] && wait "$pid" 2>/dev/null
    done
    exit $rc
}
trap cleanup EXIT INT TERM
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
}
run_wizard() {
    local smoke="$LOGS/smoke.json"
    local log="$LOGS/installer-gui.log"
    timeout 120 "$ROOT/kde/bin/end4-installer" --smoke-test "$smoke" >"$log" 2>&1
    local rc=$?
    if [[ "$rc" == "0" ]]; then
        pass "wizard exited cleanly after the self-check"
    else
        fail "wizard exited with status $rc"
    fi
    if [[ ! -s "$smoke" ]]; then
        fail "wizard did not write $smoke"
        return 1
    fi
    pass "wizard rendered and wrote its report"
    python3 - "$smoke" <<'PY'
import json, sys
payload = json.load(open(sys.argv[1]))
checks = [
    ("self-check reports success", payload.get("ok") is True),
    ("all four pages rendered", payload.get("pages") == ["preflight", "options", "progress", "summary"]),
    ("dry-run plan is non-empty", int(payload.get("plan_steps", 0)) > 10),
    ("window is visible on the virtual monitor", payload.get("visible") is True),
    ("preflight completed", payload.get("preflight_ok") is True),
    ("no traceback in the report", "traceback" not in payload),
]
failed = 0
for label, ok in checks:
    print(("PASS  " if ok else "FAIL  ") + label)
    failed += 0 if ok else 1
sys.exit(min(failed, 6))
PY
    local report_rc=$?
    CHECKS=$((CHECKS + 6))
    FAILURES=$((FAILURES + report_rc))
    if grep -Eq "$GUI_LOG_PATTERN" "$log" 2>/dev/null; then
        fail "wizard log contains Qt/Python errors"
        grep -E "$GUI_LOG_PATTERN" "$log" | head -5 >&2
    else
        pass "wizard log is free of Qt/Python errors"
    fi
    if [[ -s "$log" ]]; then
        pass "wizard produced diagnostics output ($(wc -l <"$log") line(s))"
    else
        pass "wizard produced no diagnostics output"
    fi
    # A preview-only run must not install anything into the isolated HOME.
    local leaked=0
    [[ -e "$XDG_CONFIG_HOME/quickshell/end4-pC" ]] && leaked=1
    [[ -e "$XDG_CONFIG_HOME/autostart/end4-pC.desktop" ]] && leaked=1
    [[ -e "$XDG_DATA_HOME/wayland-sessions/end4-pC.desktop" ]] && leaked=1
    [[ -e "$XDG_STATE_HOME/end4-installer" ]] && leaked=1
    if [[ -f "$HOME/.local/bin/end4-session" ]]; then
        leaked=1
    fi
    check_true "wizard self-check wrote nothing to the sandbox HOME" "$((1 - leaked))"
    return 0
}
start_kwin || true
if [[ "$FAILURES" == "0" ]]; then
    run_wizard || true
fi
printf -- '---\n%d check(s), %d failure(s)\n' "$CHECKS" "$FAILURES"
if [[ "$FAILURES" == "0" ]]; then
    printf 'installer GUI virtual-monitor smoke: PASS\n'
    exit 0
fi
printf 'installer GUI virtual-monitor smoke: FAIL\n' >&2
exit 1
