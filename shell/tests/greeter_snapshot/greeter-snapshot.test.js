// Greeter snapshot contract tests (shell-side writer for the KDE greeter
// lock theme; see docs/greeter-snapshot.md):
// - the pure JS builder emits exactly the contract fields, normalizes hex
//   palette roles, drops invalid palette/weather/timer data to null, and
//   never carries city/coordinates/window titles/media/notification data;
// - the python writer is atomic (temp + rename), enforces dir 0755 /
//   file 0644, and rejects forbidden keys without touching the destination;
// - the QML service wires the required triggers (palette, wallpaper,
//   weather, timer, lock flush, heartbeat), the >= 1 s throttle/coalesce,
//   and the greeterSnapshot IPC test hook.
// Run with:
//   node --test shell/tests/greeter_snapshot/greeter-snapshot.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { execFileSync, spawnSync } = require("node:child_process");

const rootDir = path.join(__dirname, "../../..");
const builder = require(path.join(rootDir, "shell/services/greeter_snapshot.js"));

const NOW = 1796634600;
const ROLES = {
    primary: "#cbc4cb", onPrimary: "#322f34", surface: "#141313",
    onSurface: "#e6e1e1", surfaceContainer: "#201f20",
    onSurfaceVariant: "#cbc5ca", error: "#ffb4ab", onError: "#690005",
    errorContainer: "#93000a", onErrorContainer: "#ffdad6",
    scrim: "#000000", outline: "#948f94"
};

function sampleInput(overrides = {}) {
    return {
        palette: { ...ROLES },
        darkmode: true,
        wallpaperSharp: "/home/user/Pictures/Wallpapers/wall.jpg",
        wallpaperBlurred: "/home/user/.local/share/end4-pC/greeter/wallpaper-blurred.jpg",
        primaryScreen: { name: "DP-1", width: 1920, height: 1080 },
        weather: { tempC: 21.4, condition: "Light rain", wCode: 500 },
        resources: { cpuPct: 18.2, memPct: 54, batteryPct: 84, diskPct: 61 },
        timer: { endsAtEpochSec: NOW + 600, label: "Countdown" },
        ...overrides
    };
}

function collectKeys(value, out = []) {
    if (Array.isArray(value))
        value.forEach(v => collectKeys(v, out));
    else if (value && typeof value === "object")
        for (const [k, v] of Object.entries(value)) { out.push(k); collectKeys(v, out); }
    return out;
}

const FORBIDDEN = ["city", "lat", "lon", "latitude", "longitude", "title",
    "windowtitle", "notification", "notifications", "ssid", "password",
    "media", "track", "artist", "calendar"];

test("snapshot carries exactly the contract fields", () => {
    const snap = builder.buildSnapshot(sampleInput(), NOW);
    assert.deepEqual(Object.keys(snap), [
        "schema", "generatedAtEpochSec", "writtenAt", "staleAfterSec",
        "palette", "wallpaper", "primaryScreen", "weather", "resources", "timer"
    ]);
    assert.equal(snap.schema, 1);
    assert.equal(snap.generatedAtEpochSec, NOW);
    assert.equal(snap.writtenAt, new Date(NOW * 1000).toISOString());
    assert.equal(snap.staleAfterSec, 120);
    assert.deepEqual(Object.keys(snap.wallpaper), ["blurred", "sharp"]);
    assert.ok(snap.wallpaper.sharp.startsWith("file:///"));
    assert.ok(snap.wallpaper.blurred.startsWith("file:///"));
    assert.deepEqual(snap.primaryScreen, { name: "DP-1", width: 1920, height: 1080 });
});

test("palette: 12 hex roles + variant; invalid role drops whole palette", () => {
    const snap = builder.buildSnapshot(sampleInput(), NOW);
    assert.deepEqual(Object.keys(snap.palette).sort(),
        [...builder.PALETTE_ROLES, "variant"].sort());
    for (const role of builder.PALETTE_ROLES)
        assert.match(snap.palette[role], /^#[0-9a-f]{6}([0-9a-f]{2})?$/, role);
    assert.equal(snap.palette.variant, "dark");
    assert.equal(builder.buildSnapshot(sampleInput({ darkmode: false }), NOW).palette.variant, "light");

    const missing = { ...ROLES }; delete missing.outline;
    assert.equal(builder.buildSnapshot(sampleInput({ palette: missing }), NOW).palette, null);
    assert.equal(builder.buildSnapshot(sampleInput({ palette: { ...ROLES, error: "red" } }), NOW).palette, null);
    assert.equal(builder.buildSnapshot(sampleInput({ palette: null }), NOW).palette, null);
});

test("normalizeHex accepts #rgb/#rrggbb/#aarrggbb, rejects the rest", () => {
    assert.equal(builder.normalizeHex("#CBA"), "#ccbbaa");
    assert.equal(builder.normalizeHex("#CBC4CB"), "#cbc4cb");
    assert.equal(builder.normalizeHex("#ffcbc4cb"), "#cbc4cb");
    assert.equal(builder.normalizeHex("#80cbc4cb"), "#80cbc4cb");
    assert.equal(builder.normalizeHex("cbc4cb"), null);
    assert.equal(builder.normalizeHex("#gggggg"), null);
    assert.equal(builder.normalizeHex(""), null);
    assert.equal(builder.normalizeHex(null), null);
    assert.equal(builder.normalizeHex(123), null);
});

test("weather: integer tempC, condition, freedesktop icon; absent data -> null", () => {
    const snap = builder.buildSnapshot(sampleInput(), NOW);
    assert.deepEqual(snap.weather, { tempC: 21, condition: "Light rain", icon: "weather-rain" });
    assert.equal(builder.buildSnapshot(sampleInput({ weather: null }), NOW).weather, null);
    assert.equal(builder.buildSnapshot(sampleInput({ weather: { tempC: null, condition: "Rain" } }), NOW).weather, null);
    assert.equal(builder.buildSnapshot(sampleInput({ weather: { tempC: "warm", condition: "Rain" } }), NOW).weather, null);
    assert.equal(builder.weatherIconForCode(800), "weather-clear");
    assert.equal(builder.weatherIconForCode(202), "weather-storm");
    assert.equal(builder.weatherIconForCode(601), "weather-snow");
});

test("resources: rounded+clamped, null fields stay null (no battery)", () => {
    const snap = builder.buildSnapshot(sampleInput({
        resources: { cpuPct: 18.2, memPct: 54.6, batteryPct: null, diskPct: 140 }
    }), NOW);
    assert.deepEqual(snap.resources, { cpuPct: 18, memPct: 55, batteryPct: null, diskPct: 100 });
    assert.deepEqual(builder.buildSnapshot(sampleInput({ resources: null }), NOW).resources,
        { cpuPct: null, memPct: null, batteryPct: null, diskPct: null });
});

test("timer: future end kept with label, expired/absent -> null", () => {
    assert.deepEqual(builder.buildSnapshot(sampleInput(), NOW).timer,
        { endsAtEpochSec: NOW + 600, label: "Countdown" });
    assert.equal(builder.buildSnapshot(sampleInput({ timer: { endsAtEpochSec: NOW - 1, label: "T" } }), NOW).timer, null);
    assert.equal(builder.buildSnapshot(sampleInput({ timer: null }), NOW).timer, null);
});

test("wallpaper: relative/empty -> null sharp; blurred optional", () => {
    const snap = builder.buildSnapshot(sampleInput({ wallpaperSharp: "", wallpaperBlurred: null }), NOW);
    assert.deepEqual(snap.wallpaper, { blurred: null, sharp: null });
    const spaced = builder.buildSnapshot(sampleInput({ wallpaperSharp: "/home/u/my wall.jpg" }), NOW);
    assert.equal(spaced.wallpaper.sharp, "file:///home/u/my%20wall.jpg");
});

test("no forbidden keys anywhere in the snapshot", () => {
    const snap = builder.buildSnapshot(sampleInput(), NOW);
    const keys = collectKeys(snap).map(k => k.toLowerCase());
    for (const bad of FORBIDDEN)
        assert.ok(!keys.includes(bad), `forbidden key leaked: ${bad}`);
    const text = JSON.stringify(snap).toLowerCase();
    for (const bad of ["city", "latitude", "longitude"])
        assert.ok(!text.includes(`"${bad}"`), `forbidden field leaked: ${bad}`);
});

const writer = path.join(rootDir, "shell/scripts/greeter/write_snapshot.py");

function runWriter(dest, payload) {
    return spawnSync("python3", [writer, dest, typeof payload === "string" ? payload : JSON.stringify(payload)],
        { encoding: "utf8" });
}

test("python writer: atomic write, dir 0755, file 0644, valid JSON round-trip", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "greeter-snap-"));
    try {
        const dest = path.join(tmp, "greeter", "snapshot.json");
        const snap = builder.buildSnapshot(sampleInput(), NOW);
        const res = runWriter(dest, snap);
        assert.equal(res.status, 0, res.stderr);
        assert.deepEqual(JSON.parse(fs.readFileSync(dest, "utf8")), snap);
        assert.equal(fs.statSync(path.dirname(dest)).mode & 0o777, 0o755);
        assert.equal(fs.statSync(dest).mode & 0o777, 0o644);
        // No temp leftovers from the rename protocol.
        const ini = fs.readFileSync(path.join(tmp, "greeter", "snapshot.ini"), "utf8");
        assert.deepEqual(JSON.parse(decodeURIComponent(ini.match(/^payload=(.*)$/m)[1])), snap);
        assert.deepEqual(fs.readdirSync(path.dirname(dest)).sort(), ["snapshot.ini", "snapshot.json"]);

        // Overwrite with a changed snapshot replaces content atomically.
        const snap2 = builder.buildSnapshot(sampleInput({ darkmode: false }), NOW + 5);
        assert.equal(runWriter(dest, snap2).status, 0);
        assert.equal(JSON.parse(fs.readFileSync(dest, "utf8")).generatedAtEpochSec, NOW + 5);
    } finally {
        fs.rmSync(tmp, { recursive: true, force: true });
    }
});

test("python writer: rejects forbidden keys and bad payloads, dest untouched", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "greeter-snap-"));
    try {
        const dest = path.join(tmp, "snapshot.json");
        const good = builder.buildSnapshot(sampleInput(), NOW);
        assert.equal(runWriter(dest, good).status, 0);
        const before = fs.readFileSync(dest, "utf8");
        for (const bad of [
            { ...good, weather: { tempC: 20, condition: "Rain", icon: "x", city: "Nowhere" } },
            { ...good, location: { lat: 1, lon: 2 } },
            { ...good, focusedWindowTitle: "secret doc" },
            { schema: 2 },
            "not json at all"
        ]) {
            const res = runWriter(dest, bad);
            assert.notEqual(res.status, 0, `should reject: ${JSON.stringify(bad).slice(0, 60)}`);
            assert.equal(fs.readFileSync(dest, "utf8"), before);
        }
    } finally {
        fs.rmSync(tmp, { recursive: true, force: true });
    }
});

test("QML service wiring: triggers, throttle, IPC hook, allowlist inputs", () => {
    const qml = fs.readFileSync(path.join(rootDir, "shell/services/GreeterSnapshot.qml"), "utf8");
    // Throttle/coalesce: 1000 ms timer + pending flag; heartbeat 30 s.
    assert.match(qml, /id:\s*throttleTimer/);
    assert.match(qml, /interval:\s*1000/);
    assert.match(qml, /interval:\s*30000/);
    // Triggers: palette, wallpaper, weather, timer, lock flush, resources.
    assert.match(qml, /onPaletteKeyChanged/);
    assert.match(qml, /onWallpaperSharpPathChanged/);
    assert.match(qml, /onDataChanged/);
    assert.match(qml, /onCountdownRunningChanged/);
    assert.match(qml, /onScreenLockedChanged/);
    assert.match(qml, /writeNow\(\)/);
    // IPC test hook without locking.
    assert.match(qml, /target:\s*"greeterSnapshot"/);
    assert.match(qml, /function writeNow\(\): void/);
    // Writer goes through the atomic python helper at the contract path.
    assert.match(qml, /greeterWriteScriptPath/);
    assert.match(qml, /greeterSnapshotPath/);
    assert.match(qml, /write_snapshot\.py|Directories\.greeterWriteScriptPath/);
    // Allowlist: live shell data that must never be snapshotted.
    assert.ok(!/\.city\b/.test(qml), "snapshot must not read Weather city");
    assert.ok(!/windowTitle|activeWindow|Mpris|Notifications/.test(qml),
        "snapshot must not read window titles, media or notifications");
    assert.ok(!/latitude|longitude/.test(qml), "snapshot must not read coordinates");
});

test("Directories + shell.qml wiring", () => {
    const dirs = fs.readFileSync(path.join(rootDir, "shell/modules/common/Directories.qml"), "utf8");
    assert.match(dirs, /end4-pC\/greeter/);
    assert.match(dirs, /snapshot\.json/);
    assert.match(dirs, /greeter\/write_snapshot\.py/);
    const shellQml = fs.readFileSync(path.join(rootDir, "shell/shell.qml"), "utf8");
    assert.match(shellQml, /greeterSnapshot:\s*GreeterSnapshot/);
});

test("wallpaper URLs preserve URL delimiters as filename characters and refresh changed derivatives", () => {
    const a = builder.buildSnapshot(sampleInput({
        wallpaperSharp: "/home/u/my #100%?.png", wallpaperBlurRevision: 123
    }), NOW);
    const b = builder.buildSnapshot(sampleInput({ wallpaperBlurRevision: 124 }), NOW);
    assert.equal(a.wallpaper.sharp, "file:///home/u/my%20%23100%25%3F.png");
    assert.equal(new URL(a.wallpaper.blurred).pathname, new URL(b.wallpaper.blurred).pathname);
    assert.notEqual(a.wallpaper.blurred, b.wallpaper.blurred);
});

test("blur generator creates a decodable JPEG and preserves it on decode failure", (t) => {
    const magick = ["magick", "convert"].find(cmd => spawnSync(cmd, ["-version"]).status === 0);
    if (!magick) return t.skip("ImageMagick not installed");
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "end4-wallpaper-"));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    const a = path.join(dir, "red #%.png");
    const b = path.join(dir, "blue.png");
    const out = path.join(dir, "new", "wallpaper.jpg");
    const helper = path.join(rootDir, "shell/scripts/greeter/blur_wallpaper.py");
    execFileSync(magick, ["-size", "48x48", "xc:red", a]);
    execFileSync(magick, ["-size", "48x48", "xc:blue", b]);
    const run = input => spawnSync("python3", [helper, input, out], { encoding: "utf8" });
    const first = run(a);
    assert.equal(first.status, 0, first.stderr);
    const red = fs.readFileSync(out);
    assert.deepEqual([...red.subarray(0, 3)], [255, 216, 255]);
    const second = run(b);
    assert.equal(second.status, 0, second.stderr);
    const blue = fs.readFileSync(out);
    assert.notDeepEqual(red, blue);
    fs.writeFileSync(b, "not an image");
    assert.notEqual(run(b).status, 0);
    assert.deepEqual(fs.readFileSync(out), blue);
    assert.deepEqual(fs.readdirSync(path.dirname(out)), ["wallpaper.jpg"]);
});
