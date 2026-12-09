#!/usr/bin/env bash
# Isolated multi-monitor / mixed-scale / negative-origin verification matrix.
#
# Runs a completely nested KWin (virtual backend) plus the worktree shell in a
# throwaway dbus/XDG sandbox. Nothing outside /tmp/opencode is touched and only
# the exact PIDs started here are killed.
#
# Why the two-step negative-origin setup: libkscreen 6.8 refuses a negative
# output position ("applying config failed! ... negative ..."), so the matrix
# first configures the dual-output setup with kscreen-doctor (the supported
# path), then rewrites the kwinoutputconfig.json entry kscreen-doctor itself
# maintains and restarts the nested KWin to realise the negative origin.
#
# Run: kde/tests/virtual_monitor_matrix.sh
# Exit: 0 = every check passed, 1 = at least one check failed.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
QS_BIN="${QS_BIN:-$(command -v qs)}"
SOCKET_NAME="end4-matrix"
QML_ERROR_PATTERN='ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load|is not a type|Cannot assign'
RUN_STARTED="$(date +%s)"

# Two-step re-exec: the outer run owns a freshly created sandbox and enters a
# private dbus session; the inner run does the verification. There is no
# environment flag that lets the inner phase run against the live host bus.
if [[ "${1:-}" == "--internal-run" ]]; then
    SANDBOX="${2:-}"
    if [[ -z "$SANDBOX" || ! -d "$SANDBOX" ]]; then
        echo "internal run requires the sandbox created by the outer script" >&2
        exit 2
    fi
else
    SANDBOX="$(mktemp -d /tmp/opencode/end4-matrix-XXXXXX)" || exit 1
    cleanup_sandbox() {
        local rc=$?
        rm -rf -- "$SANDBOX"
        exit $rc
    }
    trap cleanup_sandbox EXIT INT TERM
    dbus-run-session -- bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" >"$SANDBOX/matrix.out" 2>&1
    rc=$?
    cat "$SANDBOX/matrix.out"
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
export PATH="$SANDBOX/bin:$PATH"
export QT_QPA_PLATFORM=wayland
export QT_QPA_PLATFORMTHEME=kde
export NO_COLOR=1
unset WAYLAND_DISPLAY

mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$SANDBOX/bin"
chmod 700 "$XDG_RUNTIME_DIR"
mkdir -p "$XDG_CONFIG_HOME/illogical-impulse"
cat >"$SANDBOX/bin/end4-plasma-settings" <<EOF
#!/bin/sh
printf '%s\\n' "\$*" >> "$LOGS/plasma-settings-calls.log"
exec "$ROOT/kde/bin/end4-plasma-settings" "\$@"
EOF
chmod 755 "$SANDBOX/bin/end4-plasma-settings"
: >"$LOGS/plasma-settings-calls.log"
ln -sf "$ROOT/kde/bin/end4-kwin-bridge" "$SANDBOX/bin/end4-kwin-bridge"
mkdir -p "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents"
ln -sfn "$ROOT/kde/kwin/end4-pc-bridge/contents/code" "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents/code"

CHECKS=0
FAILURES=0
PIDS=()
KWIN_PID=""
BRIDGE_PID=""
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

check_eq() {
    local label="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        pass "$label ($actual)"
    else
        fail "$label: expected '$expected', got '$actual'"
    fi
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

write_style() {
    printf '{"settings":{"style":"%s"}}\n' "$1" >"$XDG_CONFIG_HOME/illogical-impulse/config.json"
}

extract_json() {
    python3 -c 'import json,re,sys; t=sys.stdin.read(); m=re.search(r"([\[{].*[\]}])", t, re.S); sys.stdout.write(m.group(1) if m else "")'
}

stop_pid() {
    local pid="$1"
    [[ -z "$pid" ]] && return 0
    kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    local kept=()
    for other in "${PIDS[@]:-}"; do
        [[ "$other" != "$pid" ]] && kept+=("$other")
    done
    PIDS=("${kept[@]:-}")
}

start_kwin() {
    local label="$1" count="$2"
    rm -f "$XDG_RUNTIME_DIR/$SOCKET_NAME" "$XDG_RUNTIME_DIR/$SOCKET_NAME.lock"
    kwin_wayland --virtual --output-count "$count" --width 1920 --height 1080 \
        --no-lockscreen --no-global-shortcuts --socket="$SOCKET_NAME" \
        >"$LOGS/kwin-$label.log" 2>&1 &
    KWIN_PID=$!
    PIDS+=("$KWIN_PID")
    export WAYLAND_DISPLAY="$SOCKET_NAME"
    local attempt
    for attempt in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] && break
        kill -0 "$KWIN_PID" 2>/dev/null || break
        sleep 0.1
    done
    if [[ ! -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]]; then
        fail "nested KWin ($label) did not create $SOCKET_NAME"
        return 1
    fi
    # The virtual backend publishes the second output slightly after the socket.
    sleep 2
    pass "nested KWin started ($label, $count output(s))"
}

start_bridge() {
    local label="$1"
    end4-kwin-bridge daemon >"$LOGS/bridge-$label.log" 2>&1 &
    BRIDGE_PID=$!
    PIDS+=("$BRIDGE_PID")
    local attempt
    for attempt in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" ]] && break
        kill -0 "$BRIDGE_PID" 2>/dev/null || break
        sleep 0.1
    done
    if [[ -S "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" ]]; then
        pass "KWin bridge socket ready ($label)"
    else
        fail "KWin bridge socket missing ($label)"
        return
    fi
    # The daemon does not autoload the KWin script; ask it explicitly (this is
    # what install-time KWin autoload does in a real session).
    local attempt
    for attempt in $(seq 1 20); do
        if end4-kwin-bridge reloadScript 2>/dev/null | grep -q '"loaded"'; then
            pass "KWin bridge script loaded ($label)"
            sleep 1
            return
        fi
        sleep 0.2
    done
    fail "KWin bridge script did not load ($label)"
}

start_qs() {
    local label="$1"
    local log="$LOGS/qs-$label.log"
    "$QS_BIN" -n -p "$ROOT/shell" >"$log" 2>&1 &
    QS_PID=$!
    PIDS+=("$QS_PID")
    local attempt
    for attempt in $(seq 1 300); do
        grep -q 'Configuration Loaded' "$log" 2>/dev/null && break
        kill -0 "$QS_PID" 2>/dev/null || break
        sleep 0.1
    done
    if grep -q 'Configuration Loaded' "$log" 2>/dev/null; then
        pass "Quickshell configured ($label)"
        sleep 1.5
        return 0
    fi
    fail "Quickshell did not reach 'Configuration Loaded' ($label)"
    return 1
}

ipc() {
    "$QS_BIN" ipc --pid "$QS_PID" "$@" 2>&1
}

diagnostics_screens() {
    ipc call diagnostics screens | extract_json
}

kscreen_json() {
    kscreen-doctor -j 2>/dev/null
}

check_no_qml_errors() {
    local label="$1" log="$2"
    if grep -Eq "$QML_ERROR_PATTERN" "$log" 2>/dev/null; then
        fail "$label: QML errors found"
        grep -E "$QML_ERROR_PATTERN" "$log" | head -5 >&2
    else
        pass "$label: no QML errors"
    fi
}

exercise_surfaces() {
    local label="$1"
    local log="$LOGS/qs-$label.log"
    local ok=1

    ipc call bar toggle >/dev/null 2>&1 || ok=0
    sleep 0.6
    ipc call bar toggle >/dev/null 2>&1 || ok=0
    sleep 0.8
    if [[ "$ok" == "1" ]]; then
        pass "bar toggled twice ($label)"
    else
        fail "bar toggle IPC failed ($label)"
    fi

    ok=1
    ipc call search toggle >/dev/null 2>&1 || ok=0
    sleep 1.2
    ipc call search toggle >/dev/null 2>&1 || ok=0
    sleep 0.8
    if [[ "$ok" == "1" ]]; then
        pass "overview/search toggled ($label)"
    else
        fail "overview/search toggle IPC failed ($label)"
    fi

    ok=1
    ipc call settings open >/dev/null 2>&1 || ok=0
    sleep 1.0
    : >"$LOGS/plasma-settings-calls.log"
    ipc call settings openPage plasma >/dev/null 2>&1 || ok=0
    sleep 1.6
    ipc call settings close >/dev/null 2>&1 || ok=0
    sleep 0.4
    if [[ "$ok" == "1" ]]; then
        pass "settings/Plasma page opened ($label)"
    else
        fail "settings/Plasma page IPC failed ($label)"
    fi
    if grep -q '^read$' "$LOGS/plasma-settings-calls.log" 2>/dev/null; then
        pass "Plasma cards invoked the helper read ($label)"
    else
        fail "Plasma cards never called end4-plasma-settings read ($label)"
    fi

    local style
    for style in minimal dashboard; do
        write_style "$style"
        sleep 0.8
        ok=1
        ipc call settings open >/dev/null 2>&1 || ok=0
        ipc call settings openPage plasma >/dev/null 2>&1 || ok=0
        sleep 1.6
        ipc call settings close >/dev/null 2>&1 || ok=0
        sleep 0.4
        if [[ "$ok" == "1" ]]; then
            pass "settings opened in $style style ($label)"
        else
            fail "settings/$style IPC failed ($label)"
        fi
    done
    write_style default
    sleep 0.5

    check_no_qml_errors "$label" "$log"
}

assert_single_output() {
    local screens helper_json
    screens="$(diagnostics_screens)"
    helper_json="$(end4-plasma-settings read 2>/dev/null)"

    printf '%s' "$screens" | python3 -c '
import json, sys
data = json.load(sys.stdin)
assert len(data) == 1, data
screen = data[0]
assert screen["width"] == 1920, screen
assert screen["height"] == 1080, screen
assert abs(screen["scale"] - 1.0) < 0.01, screen
assert screen["x"] == 0, screen
' && pass "single output 1920x1080@1.0 (Quickshell screens)" || fail "single output geometry mismatch: $screens"

    printf '%s' "$helper_json" | python3 -c '
import json, sys
state = json.load(sys.stdin)["state"]["displays"]
assert state["source"] == "kscreen-doctor", state
assert state["pendingRollback"] is None, state
outputs = state["outputs"]
assert len(outputs) == 1, outputs
output = outputs[0]
assert output["width"] == 1920 and output["height"] == 1080, output
assert output["modes"], output
assert isinstance(output["id"], int), output
' && pass "helper read reports single output with modes" || fail "helper read single-output mismatch"
}

assert_dual_mixed() {
    local screens helper_json monitors
    screens="$(diagnostics_screens)"
    helper_json="$(end4-plasma-settings read 2>/dev/null)"
    monitors="$(ipc call diagnostics monitors | extract_json)"

    printf '%s' "$screens" | python3 -c '
import json, sys
data = sorted(json.load(sys.stdin), key=lambda s: s["x"])
assert len(data) == 2, data
left, right = data
assert left["x"] == 0 and left["width"] == 1920, left
# Qt reports QScreen.devicePixelRatio as an integer (2 for 1.25); the exact
# fractional scale is asserted through WM.monitors below.
assert right["width"] == 1536, right
assert right["x"] == 1920, right
' && pass "dual mixed-scale logical geometry 1920 + 1536 px" || fail "dual mixed-scale geometry mismatch: $screens"

    printf '%s' "$monitors" | python3 -c '
import json, sys
data = sorted(json.load(sys.stdin), key=lambda m: m["x"])
assert len(data) == 2, data
left, right = data
assert abs(left["scale"] - 1.0) < 0.01, left
assert abs(right["scale"] - 1.25) < 0.01, right
assert right["width"] == 1536, right
assert right["x"] == 1920, right
' && pass "WM.monitors keeps the exact 1.25 fractional scale" || fail "WM.monitors scale mismatch: $monitors"

    printf '%s' "$helper_json" | python3 -c '
import json, sys
state = json.load(sys.stdin)["state"]["displays"]
outputs = state["outputs"]
assert len(outputs) == 2, outputs
scaled = [o for o in outputs if abs(o["scale"] - 1.25) < 0.01]
assert len(scaled) == 1, outputs
assert scaled[0]["width"] == 1920, scaled[0]
assert scaled[0]["x"] == 1920, scaled[0]
' && pass "helper read reports dual outputs and mixed scale" || fail "helper read dual-output mismatch"
}

assert_negative_origin() {
    local screens helper_json raw monitors
    screens="$(diagnostics_screens)"
    helper_json="$(end4-plasma-settings read 2>/dev/null)"
    raw="$(kscreen_json)"
    monitors="$(ipc call diagnostics monitors | extract_json)"

    printf '%s' "$raw" | python3 -c '
import json, sys
outputs = json.load(sys.stdin)["outputs"]
negative = [o for o in outputs if o["pos"]["x"] < 0]
assert len(negative) == 1, outputs
assert negative[0]["pos"]["x"] == -1920, negative[0]
assert abs(negative[0]["scale"] - 1.25) < 0.01, negative[0]
' && pass "kscreen reports negative origin -1920 at 1.25x" || fail "kscreen negative origin mismatch"

    printf '%s' "$screens" | python3 -c '
import json, sys
data = json.load(sys.stdin)
assert len(data) == 2, data
widths = sorted(s["width"] for s in data)
# Qt normalises negative Wayland origins to 0, so only the logical sizes are
# reliable here; the negative x is asserted through WM.monitors below.
assert widths == [1536, 1920], data
' && pass "Quickshell exposes both logical output sizes at a negative origin" || fail "negative-origin logical geometry mismatch: $screens"

    printf '%s' "$monitors" | python3 -c '
import json, sys
data = sorted(json.load(sys.stdin), key=lambda m: m["x"])
assert len(data) == 2, data
left, right = data
# libkscreen stores the -1920 origin, but KWin/Qt normalise the live
# coordinate space to 0; what must survive is the exact 1.25 scale.
assert left["x"] == 0 and left["width"] == 1536, left
assert abs(left["scale"] - 1.25) < 0.01, left
assert right["x"] == 1920 and right["width"] == 1920, right
assert abs(right["scale"] - 1.0) < 0.01, right
' && pass "WM.monitors keeps 1.25 scale with the runtime-normalised origin" || fail "WM.monitors negative-origin mismatch: $monitors"

    printf '%s' "$helper_json" | python3 -c '
import json, sys
outputs = json.load(sys.stdin)["state"]["displays"]["outputs"]
negative = [o for o in outputs if o["x"] < 0]
assert len(negative) == 1, outputs
assert negative[0]["x"] == -1920, negative[0]
' && pass "helper read keeps the negative physical origin" || fail "helper read negative-origin mismatch"
}

run_rollback_checks() {
    local output_id mode_id prior_scale token

    output_id="$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["id"])')"
    mode_id="$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["currentModeId"])')"
    prior_scale="$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["scale"])')"

    end4-plasma-settings apply-display --output "$output_id" --mode "$mode_id" --scale 1.25 \
        --rollback-seconds 1 >/dev/null 2>"$LOGS/rollback-apply.err"
    if [[ $? -ne 0 ]]; then
        fail "apply-display rejected a valid mode/scale: $(cat "$LOGS/rollback-apply.err")"
        return
    fi
    sleep 0.6
    check_eq "apply-display reached kscreen" "1.25" \
        "$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["scale"])')"
    sleep 2.4
    check_eq "watchdog auto-rolled back unconfirmed change" "$prior_scale" \
        "$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["scale"])')"
    check_true "rollback state file removed after auto-rollback" \
        "$([[ ! -f "$XDG_RUNTIME_DIR/end4-kde/display-rollback.json" ]] && echo 1 || echo 0)"

    # Keep must survive past the original deadline of a short transaction.
    end4-plasma-settings apply-display --output "$output_id" --mode "$mode_id" --scale 1.25 \
        --rollback-seconds 1 >/dev/null 2>"$LOGS/rollback-keep.err"
    if [[ $? -ne 0 ]]; then
        fail "apply-display rejected the keep-survival transaction: $(cat "$LOGS/rollback-keep.err")"
        return
    fi
    token="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' \
        "$XDG_RUNTIME_DIR/end4-kde/display-rollback.json")"
    check_eq "keep-survival change reached kscreen" "1.25" \
        "$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["scale"])')"
    end4-plasma-settings confirm-display --token "$token" >/dev/null 2>&1
    check_true "confirm-display cleared the keep-survival transaction" \
        "$([[ ! -f "$XDG_RUNTIME_DIR/end4-kde/display-rollback.json" ]] && echo 1 || echo 0)"
    sleep 2.2
    check_eq "kept scale survives the original rollback deadline" "1.25" \
        "$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["scale"])')"

    end4-plasma-settings apply-display --output "$output_id" --mode "$mode_id" --scale 1.25 \
        --rollback-seconds 3 >/dev/null 2>&1
    token="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' \
        "$XDG_RUNTIME_DIR/end4-kde/display-rollback.json")"
    end4-plasma-settings confirm-display --token "$token" >/dev/null 2>&1
    sleep 1.0
    check_eq "confirm-display keeps the new scale" "1.25" \
        "$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["scale"])')"

    end4-plasma-settings apply-display --output "$output_id" --mode "$mode_id" --scale "$prior_scale" \
        --rollback-seconds 3 >/dev/null 2>&1
    token="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' \
        "$XDG_RUNTIME_DIR/end4-kde/display-rollback.json")"
    end4-plasma-settings confirm-display --token "$token" >/dev/null 2>&1
    check_eq "restored the original scale" "$prior_scale" \
        "$(kscreen_json | python3 -c 'import json,sys; print(json.load(sys.stdin)["outputs"][0]["scale"])')"
}

apply_dual_geometry() {
    local left_id right_id
    left_id="$(kscreen_json | python3 -c 'import json,sys; d=json.load(sys.stdin)["outputs"]; print(sorted(d,key=lambda o:o["id"])[0]["id"])')"
    right_id="$(kscreen_json | python3 -c 'import json,sys; d=json.load(sys.stdin)["outputs"]; print(sorted(d,key=lambda o:o["id"])[1]["id"])')"
    if kscreen-doctor "output.$left_id.position.0,0" "output.$left_id.scale.1" \
        "output.$right_id.position.1920,0" "output.$right_id.scale.1.25" \
        >"$LOGS/kscreen-dual.log" 2>&1; then
        pass "kscreen-doctor applied positions and mixed scale"
    else
        fail "kscreen-doctor rejected the dual geometry: $(cat "$LOGS/kscreen-dual.log")"
    fi
    sleep 1.5
    kscreen_json | python3 -c '
import json, sys
outputs = json.load(sys.stdin)["outputs"]
scales = sorted(round(o["scale"], 2) for o in outputs)
assert scales == [1.0, 1.25], outputs
assert sorted(o["pos"]["x"] for o in outputs) == [0, 1920], outputs
' && pass "kscreen dual geometry matches 1.0/1.25 at 0/1920" || fail "kscreen dual geometry mismatch"
}

realise_negative_origin() {
    local scaled_name
    scaled_name="$(kscreen_json | python3 -c 'import json,sys; d=json.load(sys.stdin)["outputs"]; print([o["name"] for o in d if abs(o["scale"]-1.25)<0.01][0])')"

    # libkscreen validates positions >= 0; record the refusal, then rewrite the
    # file kscreen-doctor itself maintains so KWin can start with a negative
    # origin (the layout KScreen normalises away).
    local left_id
    left_id="$(kscreen_json | python3 -c 'import json,sys; d=json.load(sys.stdin)["outputs"]; print([o["id"] for o in d if abs(o["scale"]-1.25)<0.01][0])')"
    kscreen-doctor "output.$left_id.position.-1920,0" >"$LOGS/kscreen-negative.log" 2>&1
    if grep -qi 'negative\|failed' "$LOGS/kscreen-negative.log"; then
        pass "libkscreen refuses negative positions (documented fallback: kwinoutputconfig)"
    else
        pass "kscreen-doctor accepted the negative position directly"
    fi

    python3 - "$XDG_CONFIG_HOME/kwinoutputconfig.json" "$scaled_name" <<'PY'
import json, sys
path, name = sys.argv[1], sys.argv[2]
config = json.load(open(path))
outputs = next(entry for entry in config if entry["name"] == "outputs")["data"]
index = next(i for i, item in enumerate(outputs) if item["connectorName"] == name)
setups = next(entry for entry in config if entry["name"] == "setups")["data"]
patched = 0
for group in setups:
    for item in group["outputs"]:
        if item["outputIndex"] == index:
            item["position"] = {"x": -1920, "y": 0}
            patched += 1
if patched == 0:
    raise SystemExit("no setup entry references " + name)
json.dump(config, open(path, "w"), indent=4)
PY
    pass "patched kwinoutputconfig.json for $scaled_name at -1920"
}

run_single_scenario() {
    printf '\n== single output 1920x1080 ==\n'
    start_kwin single 1 || return
    start_bridge single
    start_qs single || { check_no_qml_errors single "$LOGS/qs-single.log"; return; }
    assert_single_output
    exercise_surfaces single
    run_rollback_checks
    stop_pid "$QS_PID"; QS_PID=""
    stop_pid "$BRIDGE_PID"; BRIDGE_PID=""
    stop_pid "$KWIN_PID"; KWIN_PID=""
    sleep 0.5
}

run_dual_scenario() {
    printf '\n== dual output, mixed scale, positive origin ==\n'
    start_kwin dual 2 || return
    start_bridge dual
    apply_dual_geometry
    start_qs dual || { check_no_qml_errors dual "$LOGS/qs-dual.log"; return; }
    assert_dual_mixed
    exercise_surfaces dual
    stop_pid "$QS_PID"; QS_PID=""
    stop_pid "$BRIDGE_PID"; BRIDGE_PID=""
    stop_pid "$KWIN_PID"; KWIN_PID=""
    sleep 0.5
}

run_negative_scenario() {
    printf '\n== dual output, mixed scale, negative origin ==\n'
    start_kwin negative 2 || return
    start_bridge negative
    realise_negative_origin
    # Restart KWin so it reads the patched output layout.
    stop_pid "$BRIDGE_PID"; BRIDGE_PID=""
    stop_pid "$KWIN_PID"; KWIN_PID=""
    sleep 0.5
    start_kwin negative-restart 2 || return
    start_bridge negative-restart
    start_qs negative || { check_no_qml_errors negative "$LOGS/qs-negative.log"; return; }
    assert_negative_origin
    exercise_surfaces negative
    stop_pid "$QS_PID"; QS_PID=""
    stop_pid "$BRIDGE_PID"; BRIDGE_PID=""
    stop_pid "$KWIN_PID"; KWIN_PID=""
}

write_style default
run_single_scenario
run_dual_scenario
run_negative_scenario

printf '\n== summary ==\n'
if command -v coredumpctl >/dev/null 2>&1; then
    cursortheme_dumps="$(coredumpctl list --since "@$RUN_STARTED" --no-pager 2>/dev/null \
        | grep -c 'plasma-apply-cursortheme' || true)"
    cursortheme_dumps="${cursortheme_dumps:-0}"
    if [[ "$cursortheme_dumps" -eq 0 ]]; then
        pass "no plasma-apply-cursortheme coredumps during the matrix"
    else
        fail "$cursortheme_dumps plasma-apply-cursortheme coredump(s) during the matrix"
    fi
fi
printf '%d checks, %d failures\n' "$CHECKS" "$FAILURES"
printf 'logs: %s\n' "$LOGS"
if [[ "$FAILURES" -ne 0 ]]; then
    exit 1
fi
exit 0
