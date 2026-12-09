#!/usr/bin/env bash
# Nested-KWin visual test for the end4-plasma lockscreen KPackage.
#
# Proves that /usr/lib/kscreenlocker_greet --testing --shell end4-plasma
# loads the forked Plasma/Shell package installed under a sandbox HOME
# (never /usr/share, never the real HOME), on an isolated nested KWin.
# The live session is never locked and no password is ever submitted:
# state screenshots are driven by a test-only, default-off hook file
# (test-state.ini next to the harness-written snapshot) that paints
# the message line only; it cannot reach the authenticator. Media
# state uses kde/tests/fake_mpris_player.py, a harness-only fake
# MPRIS player on the sandbox session bus. Production theme files
# must contain none of that sample data (checked below).
#
# Default run: 2 outputs at 1920x1080, states idle/media/error/
# authenticating (or only $LOCKSCREEN_TEST_STATE), screenshots +
# geometry assertions per state. LOCKSCREEN_MATRIX=1 additionally
# captures idle at the resolution matrix (1280x720, 1366x768,
# 1920x1080@1.0/@1.25, 2560x1440, 3440x1440, 3840x2160@2.0 as
# 1920x1080 logical + scale 2).
#
# Screenshots land in ${LOCKSCREEN_SCREENSHOT_DIR:-/tmp/opencode/end4-locktest}.
# Run: kde/tests/lockscreen_greeter_virtual.sh
# Exit: 0 = all checks pass, 1 = failure.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PKG_SRC="$ROOT/kde/lock-theme/end4-plasma"
CAPTURE="$ROOT/kde/bin/end4-screenshot-capture"
GEOM_CHECK="$ROOT/kde/tests/lockscreen_geometry_check.py"
FAKE_MPRIS="$ROOT/kde/tests/fake_mpris_player.py"
GREETER=/usr/lib/kscreenlocker_greet
SOCKET_NAME="end4-locktest"
OUT_DIR="${LOCKSCREEN_SCREENSHOT_DIR:-/tmp/opencode/end4-locktest}"
QML_ERROR_PATTERN='ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load|is not a type|Cannot assign|Failed to load the fallback|Cannot read property'
MATRIX="${LOCKSCREEN_MATRIX:-0}"
ONLY_STATE="${LOCKSCREEN_TEST_STATE:-}"

# Two-step re-exec: the outer run owns a freshly created sandbox and enters a
# private dbus session; the inner run does the verification (same pattern as
# virtual_monitor_matrix.sh).
if [[ "${1:-}" == "--internal-run" ]]; then
    SANDBOX="${2:-}"
    if [[ -z "$SANDBOX" || ! -d "$SANDBOX" ]]; then
        echo "internal run requires the sandbox created by the outer script" >&2
        exit 2
    fi
else
    SANDBOX="$(mktemp -d /tmp/opencode/end4-locktest-XXXXXX)" || exit 1
    cleanup_sandbox() {
        local rc=$?
        rm -rf -- "$SANDBOX"
        exit $rc
    }
    trap cleanup_sandbox EXIT INT TERM
    mkdir -p "$OUT_DIR"
    dbus-run-session -- bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" >"$SANDBOX/test.out" 2>&1
    rc=$?
    cat "$SANDBOX/test.out"
    exit $rc
fi

LOGS="$SANDBOX/logs"
mkdir -p "$LOGS" "$OUT_DIR" "$OUT_DIR/matrix"

export HOME="$SANDBOX/home"
export XDG_CONFIG_HOME="$SANDBOX/config"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_STATE_HOME="$SANDBOX/state"
export XDG_CACHE_HOME="$SANDBOX/cache"
export XDG_RUNTIME_DIR="$SANDBOX/runtime"
export QT_QPA_PLATFORM=wayland
export QT_QPA_PLATFORMTHEME=kde
unset QML_XHR_ALLOW_FILE_READ
export NO_COLOR=1
unset WAYLAND_DISPLAY

# Dark system scheme in the sandbox, matching the mockup preset
# (the theme selects its static palette from the system scheme).
mkdir -p "$XDG_CONFIG_HOME"
cat > "$XDG_CONFIG_HOME/kdeglobals" <<'EOF'
[General]
ColorScheme=BreezeDark
[KDE]
LookAndFeelPackage=org.kde.breezedark.desktop
EOF
cat > "$XDG_CONFIG_HOME/plasmarc" <<'EOF'
[Theme]
name=breeze-dark
EOF
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

CHECKS=0
FAILURES=0
PIDS=()
KWIN_PID=""
GREETER_PID=""
FAKE_PID=""

pass() { CHECKS=$((CHECKS + 1)); printf 'PASS  %s\n' "$*"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL  %s\n' "$*" >&2; }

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

stop_pid() {
    local pid="${1:-}"
    [[ -n "$pid" ]] && kill -9 "$pid" 2>/dev/null
    [[ -n "$pid" ]] && wait "$pid" 2>/dev/null
    return 0
}

# --- install package into sandbox HOME only -------------------------------
INSTALL_DIR="$XDG_DATA_HOME/plasma/shells/end4-plasma"
mkdir -p "$(dirname "$INSTALL_DIR")"
cp -r "$PKG_SRC" "$INSTALL_DIR"
if [[ -f "$INSTALL_DIR/metadata.json" && -f "$INSTALL_DIR/contents/lockscreen/LockScreen.qml" ]]; then
    pass "package installed into sandbox HOME ($INSTALL_DIR)"
else
    fail "package install into sandbox HOME incomplete"
fi

# Authentication flows stay byte-identical; permit only MainBlock styling.
for f in NoPasswordUnlock.qml PasswordSync.qml; do
    stock="/usr/share/plasma/shells/org.kde.plasma.desktop/contents/lockscreen/$f"
    if [[ -f "$stock" ]] && cmp -s "$stock" "$PKG_SRC/contents/lockscreen/$f"; then
        pass "$f byte-identical to stock"
    else
        fail "$f differs from stock (or stock missing)"
    fi
done

if python3 - "$PKG_SRC/contents/lockscreen/MainBlock.qml" <<'QML'
from pathlib import Path
import sys
stock = Path("/usr/share/plasma/shells/org.kde.plasma.desktop/contents/lockscreen/MainBlock.qml").read_text()
themed = Path(sys.argv[1]).read_text()
expected = stock.replace(
    "    property bool lockScreenUiVisible: false\n",
    "    property bool lockScreenUiVisible: false\n    property bool inputError: false\n",
    1,
).replace(
    "        PlasmaExtras.PasswordField {\n            id: passwordBox\n",
    "        End4PasswordField {\n            id: passwordBox\n            showError: sessionManager.inputError\n",
    1,
).replace(
    "        PlasmaComponents3.Button {\n            id: loginButton\n",
    "        End4PillButton {\n            id: loginButton\n            emphasized: true\n",
    1,
)
raise SystemExit(0 if themed == expected and expected != stock else 1)
QML
then
    pass "MainBlock changes only the field and button skin; auth flow matches stock"
else
    fail "MainBlock contains unexpected changes beyond the password-field skin"
fi

# No fabricated/sample content in production theme files. The fake
# player and harness snapshot data live only under kde/tests/.
if python3 - "$PKG_SRC" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
forbidden = ["midnight run", "paper suns", "harness track", "harness artist",
             "harness album", "sample track", "demo track", "now playing",
             "countdown running", "light rain", "end4test", "fake-mpris"]
bad = []
for path in root.rglob("*"):
    if path.is_file() and path.suffix.lower() in {".qml", ".json", ".xml", ".conf"}:
        text = path.read_text(errors="replace").lower()
        for token in forbidden:
            if token in text:
                bad.append(f"{path}: {token}")
if bad:
    print("\n".join(bad), file=sys.stderr)
    sys.exit(1)
sys.exit(0)
PY
then
    pass "no sample/demo content in production theme files"
else
    fail "production theme files contain sample/demo content"
fi

# --- helpers ---------------------------------------------------------------
start_kwin() {
    local width="$1" height="$2" outputs="$3"
    kwin_wayland --virtual --output-count "$outputs" --width "$width" --height "$height" \
        --socket="$SOCKET_NAME" >"$LOGS/kwin-$width-$height.log" 2>&1 &
    KWIN_PID=$!
    PIDS+=("$KWIN_PID")
    export WAYLAND_DISPLAY="$SOCKET_NAME"
    for _ in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] && break
        kill -0 "$KWIN_PID" 2>/dev/null || break
        sleep 0.1
    done
    if [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]]; then
        pass "nested KWin started (${width}x${height}, ${outputs} outputs)"
        sleep 2
        return 0
    fi
    fail "nested KWin did not create $SOCKET_NAME (${width}x${height})"
    return 1
}

stop_kwin() {
    stop_pid "$KWIN_PID"
    KWIN_PID=""
    # Remove stale kwin pid bookkeeping entry.
    local kept=()
    for pid in "${PIDS[@]:-}"; do
        [[ "$pid" != "${KWIN_PID:-}" && -n "$pid" ]] && kept+=("$pid")
    done
    PIDS=("${kept[@]:-}")
    sleep 1
}

list_outputs() {
    kscreen-doctor -j 2>/dev/null \
        | python3 -c 'import json,sys; [print(o["name"]) for o in json.load(sys.stdin)["outputs"]]' 2>/dev/null
}

write_snapshot() {
    local primary="$1"
    local dir="$XDG_DATA_HOME/end4-pC/greeter"
    mkdir -p "$dir"
    python3 - "$dir/snapshot.json" "$primary" "$ROOT/shell/scripts/greeter/write_snapshot.py" <<'PY'
import datetime, json, subprocess, sys
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
doc = {
    "schema": 1,
    "writtenAt": now,
    "staleAfterSec": 120,
    "palette": None,
    "wallpaper": {"blurred": "", "sharp": ""},
    "primaryScreen": {"name": sys.argv[2], "width": 1920, "height": 1080},
    "weather": {"tempC": 21, "condition": "Light rain", "icon": "weather-showers"},
    "resources": {"cpuPct": 18, "memPct": 54, "batteryPct": 84, "diskPct": 61},
    "timer": None,
}
subprocess.run([sys.executable, sys.argv[3], sys.argv[1], json.dumps(doc)], check=True)
PY
}

write_test_state() {
    local state="$1"
    printf '[General]\nstate=%s\ngeometry=1\n' "$state" > "$XDG_DATA_HOME/end4-pC/greeter/test-state.ini"
}

check_frame() {
    local shot="$1"
    python3 - "$shot" <<'PY'
import sys
from PIL import Image
import numpy as np
im = Image.open(sys.argv[1]).convert("RGB")
a = np.asarray(im, dtype=float)
print(f"{sys.argv[1]}: {im.size[0]}x{im.size[1]} stddev={a.std():.2f}", file=sys.stderr)
sys.exit(0 if a.std() > 1.0 else 1)
PY
}

# run_greeter STATE LOG_SUFFIX EXPECTED_W EXPECTED_H SHOT_PREFIX [SCALE]
run_greeter() {
    local state="$1" suffix="$2" exp_w="$3" exp_h="$4" shot_prefix="$5" scale="${6:-1.0}"
    local log="$LOGS/greeter-$suffix.log"
    write_test_state "$state"

    FAKE_PID=""
    if [[ "$state" == "media" ]]; then
        python3 "$FAKE_MPRIS" >"$LOGS/fake-mpris.log" 2>&1 &
        FAKE_PID=$!
        PIDS+=("$FAKE_PID")
        sleep 1
    fi

    QT_FORCE_STDERR_LOGGING=1 "$GREETER" --testing --shell end4-plasma >"$log" 2>&1 &
    GREETER_PID=$!
    PIDS+=("$GREETER_PID")

    local loaded=0
    for _ in $(seq 1 300); do
        grep -q "end4-plasma lockscreen theme loaded" "$log" 2>/dev/null && { loaded=1; break; }
        kill -0 "$GREETER_PID" 2>/dev/null || break
        sleep 0.1
    done
    if [[ "$loaded" == "1" ]]; then
        pass "[$suffix] greeter loaded end4-plasma theme (log marker)"
    else
        fail "[$suffix] greeter did not log the end4-plasma load marker"
    fi
    if grep -q "authenticator context present" "$log"; then
        pass "[$suffix] authenticator context property present"
    else
        fail "[$suffix] authenticator context log line missing"
    fi
    mapfile -t OUTPUTS < <(list_outputs)
    if [[ "${#OUTPUTS[@]}" -lt 1 ]]; then
        fail "[$suffix] expected >=1 output from kscreen-doctor"
    fi

    sleep 3
    if grep -Eq "$QML_ERROR_PATTERN" "$log"; then
        fail "[$suffix] QML errors in greeter log"
        grep -E "$QML_ERROR_PATTERN" "$log" | head -3 >&2
    else
        pass "[$suffix] no QML errors in greeter log"
    fi
    if grep -q "END4IC1 snapshot loaded" "$log"; then
        pass "[$suffix] IC1 local Qt settings snapshot read + parse OK"
        grep "END4IC1 snapshot loaded" "$log" | head -1 >&2
    else
        fail "[$suffix] IC1 snapshot not loaded (see greeter log)"
        grep "END4IC1\|XMLHttpRequest" "$log" | head -3 >&2 || true
    fi
    if grep -q "END4IC4 revealPasswordEnabledBefore=.*after=false" "$log"; then
        pass "[$suffix] IC4 reveal-password not exposed: $(grep -o 'END4IC4.*' "$log" | head -1)"
    else
        fail "[$suffix] IC4 reveal-password still exposed or not checked"
        grep "END4IC4" "$log" | head -2 >&2 || true
    fi
    for out in "${OUTPUTS[@]:-}"; do
        [[ -z "$out" ]] && continue
        local shot="${shot_prefix}-${out}.png"
        if python3 "$CAPTURE" "$out" "$shot" 2>"$LOGS/capture-$suffix-$out.log"; then
            pass "[$suffix] screenshot captured for output $out ($shot)"
        else
            fail "[$suffix] screenshot failed for output $out"
            tail -5 "$LOGS/capture-$suffix-$out.log" >&2
        fi
        if [[ -s "$shot" ]] && check_frame "$shot"; then
            pass "[$suffix] screenshot $out is a non-blank frame"
        else
            fail "[$suffix] screenshot $out is blank or invalid"
        fi
    done

    # Geometry assertions (primary = first output, secondary = second).
    sleep 2
    local primary="${OUTPUTS[0]:-}" secondary="${OUTPUTS[1]:-}"
    if [[ -n "$primary" ]] && python3 "$GEOM_CHECK" "$log" "$exp_w" "$exp_h" "$primary" "$secondary" >"$LOGS/geometry-$suffix.log" 2>&1; then
        pass "[$suffix] geometry assertions (${exp_w}x${exp_h} scale=$scale)"
        cat "$LOGS/geometry-$suffix.log" >&2
    else
        fail "[$suffix] geometry assertions (${exp_w}x${exp_h} scale=$scale)"
        cat "$LOGS/geometry-$suffix.log" >&2 || true
        grep "END4GEOM" "$log" | tail -3 >&2 || true
    fi

    stop_pid "$GREETER_PID"; GREETER_PID=""
    stop_pid "$FAKE_PID"; FAKE_PID=""
    sleep 1
}

# --- main scenario: 2 outputs, state screenshots ---------------------------
test_width="${LOCKSCREEN_TEST_WIDTH:-1920}"
test_height="${LOCKSCREEN_TEST_HEIGHT:-1080}"
start_kwin "$test_width" "$test_height" 2 || exit 1

mapfile -t MAIN_OUTPUTS < <(list_outputs)
write_snapshot "${MAIN_OUTPUTS[0]:-}"

STATES=()
if [[ -n "$ONLY_STATE" ]]; then
    STATES=("$ONLY_STATE")
else
    STATES=(idle media error authenticating)
fi

for state in "${STATES[@]}"; do
    run_greeter "$state" "$state" "$test_width" "$test_height" "$OUT_DIR/$state"
    if [[ "$state" == "idle" ]]; then
        # Legacy filenames for existing consumers.
        for out in "${MAIN_OUTPUTS[@]:-}"; do
            [[ -n "$out" ]] && cp "$OUT_DIR/idle-$out.png" "$OUT_DIR/output-$out.png" 2>/dev/null || true
        done
    fi
done
cp "$LOGS/greeter-idle.log" "$OUT_DIR/greeter.log" 2>/dev/null || true

# --- resolution matrix (LOCKSCREEN_MATRIX=1) --------------------------------
if [[ "$MATRIX" == "1" ]]; then
    stop_kwin
    # logicalW logicalH scale physicalLabel
    MATRIX_ROWS=(
        "1280 720 1.0 1280x720"
        "1366 768 1.0 1366x768"
        "1920 1080 1.0 1920x1080"
        "1920 1080 1.25 1920x1080@1.25"
        "2560 1440 1.0 2560x1440"
        "3440 1440 1.0 3440x1440"
        "1920 1080 2.0 3840x2160@2.0"
    )
    for row in "${MATRIX_ROWS[@]}"; do
        read -r lw lh scale label <<<"$row"
        slug="$(echo "$label" | tr '@.' '__')"
        start_kwin "$lw" "$lh" 1 || continue
        mapfile -t M_OUTPUTS < <(list_outputs)
        write_snapshot "${M_OUTPUTS[0]:-}"
        if [[ "$scale" != "1.0" && -n "${M_OUTPUTS[0]:-}" ]]; then
            kscreen-doctor "output.${M_OUTPUTS[0]}.scale.$scale" >>"$LOGS/matrix-scale.log" 2>&1 || true
            sleep 1
        fi
        printf 'matrix %s logical %sx%s scale %s outputs %s\n' "$label" "$lw" "$lh" "$scale" "${M_OUTPUTS[*]}" >&2
        run_greeter idle "matrix-$slug" "$lw" "$lh" "$OUT_DIR/matrix/$label-idle" "$scale"
        stop_kwin
    done
fi

echo "checks=$CHECKS failures=$FAILURES"
echo "screenshots: $OUT_DIR"
for f in "$LOGS"/greeter-*.log; do
    [[ -f "$f" ]] && cp "$f" "$OUT_DIR/$(basename "$f")" 2>/dev/null || true
done
echo "greeter log tail:"
tail -15 "$LOGS/greeter-${STATES[-1]}.log" >&2 || true

if [[ "$FAILURES" == "0" ]]; then
    exit 0
fi
exit 1
