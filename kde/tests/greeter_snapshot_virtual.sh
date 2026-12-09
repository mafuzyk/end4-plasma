#!/usr/bin/env bash
# Isolated nested-KWin validation for the shell-side greeter snapshot.
#
# Runs a completely nested KWin (virtual backend, 2 outputs) plus the
# worktree shell in a throwaway dbus/XDG sandbox. Verifies that
# ~/.local/share/end4-pC/greeter/snapshot.json appears via IPC/startup
# (without locking), matches the contract in docs/greeter-snapshot.md,
# carries no city/coordinates/window titles, and updates when the
# wallpaper config and the generated material colors (preset path)
# change. Only the exact PIDs spawned here are killed.
#
# Run: bash kde/tests/greeter_snapshot_virtual.sh
# Exit: 0 = every check passed, 1 = at least one check failed.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
QS_BIN="${QS_BIN:-$(command -v qs)}"
SOCKET_NAME="end4-greeter-snap"
QML_ERROR_PATTERN='ReferenceError|TypeError|Unable to assign|Binding loop|Cannot load|is not a type|Cannot assign'
CITY_SENTINEL="Zztestcity"

if [[ "${1:-}" == "--internal-run" ]]; then
    SANDBOX="${2:-}"
    [[ -n "$SANDBOX" && -d "$SANDBOX" ]] || { echo "internal run requires sandbox" >&2; exit 2; }
else
    SANDBOX="$(mktemp -d /tmp/opencode/end4-greeter-snap-XXXXXX)" || exit 1
    cleanup_sandbox() { local rc=$?; rm -rf -- "$SANDBOX"; exit $rc; }
    trap cleanup_sandbox EXIT INT TERM
    dbus-run-session -- bash "${BASH_SOURCE[0]}" --internal-run "$SANDBOX" >"$SANDBOX/run.out" 2>&1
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
export PATH="$SANDBOX/bin:$PATH"
export QT_QPA_PLATFORM=wayland
export QT_QPA_PLATFORMTHEME=kde
export XDG_CURRENT_DESKTOP=KDE
export XDG_SESSION_DESKTOP=KDE
export NO_COLOR=1
unset WAYLAND_DISPLAY

mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" \
         "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$SANDBOX/bin"
chmod 700 "$XDG_RUNTIME_DIR"

# Bridge (same wiring as virtual_monitor_matrix.sh) so the shell runs in
# a faithful KWin session.
ln -sf "$ROOT/kde/bin/end4-kwin-bridge" "$SANDBOX/bin/end4-kwin-bridge"
mkdir -p "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents"
ln -sfn "$ROOT/kde/kwin/end4-pc-bridge/contents/code" "$XDG_DATA_HOME/kwin/scripts/end4-pc-bridge/contents/code"

# Two fake wallpapers and a dark generated palette, seeded before start.
WALL_DIR="$HOME/Pictures/Wallpapers"
mkdir -p "$WALL_DIR"
magick -size 800x600 gradient:'#7a1f2b-'#201f20 "$WALL_DIR/wall-a.png"
magick -size 800x600 gradient:'#1f4d3a-'#141313 "$WALL_DIR/wall-b.png"

# StandardPaths.StateLocation appends the app name ("quickshell").
STATE_DIR="$XDG_STATE_HOME/quickshell/user/generated"
mkdir -p "$STATE_DIR"
write_colors() { # variant(primary, background)
    python3 - "$STATE_DIR/colors.json" "$1" "$2" <<'PY'
import json, sys
path, primary, background = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "primary": primary, "on_primary": "#111111", "surface": background,
    "on_surface": "#eeeeee", "surface_container": "#201f20",
    "on_surface_variant": "#cbc5ca", "error": "#ffb4ab",
    "on_error": "#690005", "error_container": "#93000a",
    "on_error_container": "#ffdad6", "scrim": "#000000",
    "outline": "#948f94", "background": background,
}
with open(path, "w") as fh:
    json.dump(data, fh)
PY
}
write_colors "#aabbcc" "#141313"

# A fresh HOME is a "first run": FirstRunExperience would overwrite the
# seeded wallpaperPath with the bundled default via switchwall.sh.
# Pre-seed its marker so the seeded config survives startup.
mkdir -p "$XDG_STATE_HOME/quickshell/user"
printf '%s\n' "This file is just here to confirm you've been greeted :>" \
    >"$XDG_STATE_HOME/quickshell/user/first_run.txt"

mkdir -p "$XDG_CONFIG_HOME/illogical-impulse"
write_config() { # wallpaper path
    python3 - "$XDG_CONFIG_HOME/illogical-impulse/config.json" "$1" "$CITY_SENTINEL" <<'PY'
import json, sys
path, wallpaper, city = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "settings": {"style": "default"},
    "background": {"wallpaperPath": wallpaper},
    "bar": {"weather": {"city": city}},
}
with open(path, "w") as fh:
    json.dump(data, fh)
PY
}
write_config "$WALL_DIR/wall-a.png"

SNAPSHOT="$XDG_DATA_HOME/end4-pC/greeter/snapshot.json"
CHECKS=0; FAILURES=0; PIDS=(); KWIN_PID=""; BRIDGE_PID=""; QS_PID=""

pass() { CHECKS=$((CHECKS + 1)); printf 'PASS  %s\n' "$*"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL  %s\n' "$*" >&2; }

cleanup() {
    local rc=$?
    for pid in "${PIDS[@]:-}"; do [[ -n "$pid" ]] && kill -9 "$pid" 2>/dev/null; done
    for pid in "${PIDS[@]:-}"; do [[ -n "$pid" ]] && wait "$pid" 2>/dev/null; done
    exit $rc
}
trap cleanup EXIT INT TERM

start_kwin() {
    kwin_wayland --virtual --output-count 2 --width 1920 --height 1080 \
        --no-lockscreen --no-global-shortcuts --socket="$SOCKET_NAME" \
        >"$LOGS/kwin.log" 2>&1 &
    KWIN_PID=$!; PIDS+=("$KWIN_PID")
    export WAYLAND_DISPLAY="$SOCKET_NAME"
    for _ in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] && break
        kill -0 "$KWIN_PID" 2>/dev/null || break
        sleep 0.1
    done
    [[ -S "$XDG_RUNTIME_DIR/$SOCKET_NAME" ]] || { fail "nested KWin did not create socket"; return 1; }
    sleep 2
    pass "nested KWin started (2 virtual outputs)"
}

start_bridge() {
    end4-kwin-bridge daemon >"$LOGS/bridge.log" 2>&1 &
    BRIDGE_PID=$!; PIDS+=("$BRIDGE_PID")
    for _ in $(seq 1 100); do
        [[ -S "$XDG_RUNTIME_DIR/end4-kde/bridge.sock" ]] && break
        kill -0 "$BRIDGE_PID" 2>/dev/null || break
        sleep 0.1
    done
    local attempt
    for attempt in $(seq 1 20); do
        if end4-kwin-bridge reloadScript 2>/dev/null | grep -q '"loaded"'; then
            pass "KWin bridge script loaded"; return 0
        fi
        sleep 0.2
    done
    fail "KWin bridge script did not load"
}

start_qs() {
    "$QS_BIN" -n -p "$ROOT/shell" >"$LOGS/qs.log" 2>&1 &
    QS_PID=$!; PIDS+=("$QS_PID")
    # Cold QML import scanning on a fresh cache can take over a minute on
    # rotational storage; wait up to 180 s for the shell to come up.
    for _ in $(seq 1 1800); do
        grep -q 'Configuration Loaded' "$LOGS/qs.log" 2>/dev/null && break
        kill -0 "$QS_PID" 2>/dev/null || break
        sleep 0.1
    done
    if grep -q 'Configuration Loaded' "$LOGS/qs.log" 2>/dev/null; then
        pass "Quickshell configured"; sleep 1.5; return 0
    fi
    fail "Quickshell did not reach 'Configuration Loaded'"; return 1
}

ipc() { "$QS_BIN" ipc --pid "$QS_PID" "$@" 2>&1; }

# Poll until python predicate over snapshot.json is true (timeout seconds).
wait_snapshot() { # timeout label python-expr-on-d
    local timeout="$1" label="$2" expr="$3"
    local deadline=$(( $(date +%s) + timeout ))
    while :; do
        if [[ -f "$SNAPSHOT" ]] && python3 -c "
import json,sys
try: d=json.load(open('$SNAPSHOT'))
except Exception: sys.exit(1)
sys.exit(0 if ($expr) else 1)
" 2>/dev/null; then
            pass "$label"; return 0
        fi
        [[ $(date +%s) -lt $deadline ]] || {
            fail "$label (timeout)"
            [[ -f "$SNAPSHOT" ]] && { printf '%s\n' "--- snapshot at timeout ---" >&2; cat "$SNAPSHOT" >&2; }
            return 1
        }
        sleep 0.5
    done
}

check_contract() { # label
    python3 - "$SNAPSHOT" "$CITY_SENTINEL" <<'PY' && pass "$1: contract fields, modes via stat below" || fail "$1: contract violation"
import json, sys
path, city = sys.argv[1], sys.argv[2]
raw = open(path).read()
assert city not in raw, "weather city leaked into snapshot"
d = json.loads(raw)
assert d["schema"] == 1
assert isinstance(d["generatedAtEpochSec"], int) and d["generatedAtEpochSec"] > 0
assert d["staleAfterSec"] == 120
roles = ["primary","onPrimary","surface","onSurface","surfaceContainer",
         "onSurfaceVariant","error","onError","errorContainer",
         "onErrorContainer","scrim","outline"]
if d["palette"] is not None:
    for r in roles:
        v = d["palette"][r]
        assert isinstance(v, str) and v.startswith("#") and len(v) in (7, 9), (r, v)
    assert d["palette"]["variant"] in ("dark", "light")
assert isinstance(d["wallpaper"], dict)
assert "sharp" in d["wallpaper"] and "blurred" in d["wallpaper"]
assert d["primaryScreen"] and d["primaryScreen"]["name"], "primaryScreen.name empty"
assert set(d["resources"]) == {"cpuPct","memPct","batteryPct","diskPct"}
if d["weather"] is not None:
    assert set(d["weather"]) == {"tempC","condition","icon"}, d["weather"]
if d["timer"] is not None:
    assert set(d["timer"]) == {"endsAtEpochSec","label"}, d["timer"]
FORBIDDEN = {"city","lat","lon","latitude","longitude","notification",
             "notifications","ssid","password","media","track","artist"}
def walk(o):
    if isinstance(o, dict):
        for k, v in o.items():
            assert k.lower() not in FORBIDDEN, f"forbidden key {k}"
            walk(v)
    elif isinstance(o, list):
        for v in o: walk(v)
walk(d)
assert "window" not in raw.lower().replace("wallpaper", ""), "window data leaked"
PY
    local dmode fmode
    dmode="$(stat -c %a "$(dirname "$SNAPSHOT")")"
    fmode="$(stat -c %a "$SNAPSHOT")"
    [[ "$dmode" == "755" ]] && pass "$1: directory mode 0755" || fail "$1: directory mode $dmode != 755"
    [[ "$fmode" == "644" ]] && pass "$1: file mode 0644" || fail "$1: file mode $fmode != 644"
}

preserve_evidence() {
    mkdir -p /tmp/opencode/greeter-snapshot-evidence
    cp "$LOGS/qs.log" /tmp/opencode/greeter-snapshot-evidence/qs.log 2>/dev/null || true
    cp "$LOGS/kwin.log" /tmp/opencode/greeter-snapshot-evidence/kwin.log 2>/dev/null || true
    cp "$LOGS/bridge.log" /tmp/opencode/greeter-snapshot-evidence/bridge.log 2>/dev/null || true
    find "$XDG_RUNTIME_DIR/quickshell" -name 'log.qslog' -exec cp {} /tmp/opencode/greeter-snapshot-evidence/log.qslog \; 2>/dev/null || true
    [[ -f "$SNAPSHOT" ]] && cp "$SNAPSHOT" /tmp/opencode/greeter-snapshot-evidence/snapshot.json || true
}

start_kwin || { preserve_evidence; exit 1; }
start_bridge
start_qs || { preserve_evidence; printf '%s\n' "--- qs.log (full) ---" >&2; cat "$LOGS/qs.log" >&2; exit 1; }
sleep 2

# 1) Startup write appears without any lock/IPC, contract-valid.
wait_snapshot 60 "snapshot appeared after startup (seeded dark palette + wallpaper A)" \
    "d['palette'] and d['palette']['variant']=='dark' and d['palette']['primary'].lower()=='#aabbcc' and (d['wallpaper']['sharp'] or '').endswith('wall-a.png')"
check_contract "initial"

# 2) IPC test hook forces a fresh write.
before="$(python3 -c "import json;print(json.load(open('$SNAPSHOT'))['generatedAtEpochSec'])")"
ipc call greeterSnapshot writeNow >/dev/null 2>&1 || fail "IPC greeterSnapshot writeNow failed"
wait_snapshot 30 "IPC writeNow refreshed generatedAtEpochSec" \
    "d['generatedAtEpochSec'] > $before"

# 3) Wallpaper change via config: sharp updates, blurred derivative appears.
write_config "$WALL_DIR/wall-b.png"
wait_snapshot 90 "wallpaper change updated sharp + generated blurred derivative" \
    "(d['wallpaper']['sharp'] or '').endswith('wall-b.png') and d['wallpaper']['blurred'] and d['wallpaper']['blurred'].split('?')[0].endswith('wallpaper-blurred.jpg')"
[[ -f "$XDG_DATA_HOME/end4-pC/greeter/wallpaper-blurred.jpg" ]] \
    && pass "pre-blurred derivative file exists" || fail "pre-blurred derivative file missing"
check_contract "after wallpaper change"

# 4) Preset/palette change via generated material colors: variant flips.
write_colors "#123456" "#f5f0f0"
wait_snapshot 60 "palette change (preset colors) flipped variant to light" \
    "d['palette'] and d['palette']['variant']=='light' and d['palette']['primary'].lower()=='#123456'"
check_contract "after palette change"

if grep -Eq "$QML_ERROR_PATTERN" "$LOGS/qs.log"; then
    fail "QML errors in shell log"
    grep -E "$QML_ERROR_PATTERN" "$LOGS/qs.log" | head -8 >&2
else
    pass "no QML errors in shell log"
fi

# Optional pairing with the real root-created slot, only in a disposable guest.
if [[ "${END4_QA_SDDM_SELECTION:-}" == "1" ]]; then
    selector=/var/lib/end4-plasma-sddm-preset/light
    wait_mode() {
        for _ in $(seq 1 80); do
            if [[ "$(stat -c %a "$selector" 2>/dev/null)" == "$1" ]]; then
                pass "SDDM bundled selector: $2"
                return
            fi
            sleep 0.25
        done
        fail "SDDM bundled selector did not switch to $2"
    }
    bundled="$ROOT/kde/login/sddm-theme/end4-plasma"
    write_config "$bundled/wallpaper-light-blurred.jpg"
    wait_mode 644 light
    write_config "$WALL_DIR/wall-b.png"
    wait_mode 600 "default for the private wallpaper"
    write_config "$bundled/wallpaper-light-blurred.jpg"
    wait_mode 644 "light again"
fi

printf '%s\n' "--- final snapshot (sandbox paths) ---"
cat "$SNAPSHOT"
preserve_evidence

printf 'greeter-snapshot virtual: %d/%d checks passed\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" == "0" ]]
