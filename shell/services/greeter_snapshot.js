// Pure builder for the greeter snapshot (see GreeterSnapshot.qml and
// docs/greeter-snapshot.md). Intentionally free of QML/pragma syntax so the
// same file runs under the QML JS engine and under `node --test`.
//
// Contract (LOCKSCREEN-GREETER-DESIGN.md section 2.2 plus the assignment
// fields generatedAtEpochSec / palette.variant):
//   { schema, generatedAtEpochSec, writtenAt, staleAfterSec, palette,
//     wallpaper: { blurred, sharp }, primaryScreen: { name, width, height },
//     weather: { tempC, condition, icon } | null,
//     resources: { cpuPct, memPct, batteryPct, diskPct },
//     timer: { endsAtEpochSec, label } | null }
// Forbidden by construction (allowlist inputs only): city/location names,
// coordinates, SSIDs, window titles, notification content/counts, calendar
// events, file/document names beyond the wallpaper paths the caller chooses,
// clipboard and password material. Media is never snapshotted (live MPRIS
// in the greeter only).

var PALETTE_ROLES = [
    "primary", "onPrimary", "surface", "onSurface", "surfaceContainer",
    "onSurfaceVariant", "error", "onError", "errorContainer",
    "onErrorContainer", "scrim", "outline"
];

var SCHEMA = 1;
var STALE_AFTER_SEC = 120;

function normalizeHex(value) {
    if (typeof value !== "string")
        return null;
    var s = value.trim().toLowerCase();
    var m = s.match(/^#([0-9a-f]{3})$/);
    if (m) {
        var h = m[1];
        return "#" + h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
    }
    m = s.match(/^#([0-9a-f]{6})$/);
    if (m)
        return "#" + m[1];
    m = s.match(/^#([0-9a-f]{8})$/);
    if (m) {
        // #aarrggbb: keep alpha only when it is not fully opaque.
        return m[1].slice(0, 2) === "ff" ? "#" + m[1].slice(2) : "#" + m[1];
    }
    return null;
}

function buildPalette(roles, darkmode) {
    if (!roles)
        return null;
    var out = {};
    for (var i = 0; i < PALETTE_ROLES.length; i++) {
        var role = PALETTE_ROLES[i];
        var hex = normalizeHex(roles[role]);
        if (!hex)
            return null;
        out[role] = hex;
    }
    out.variant = darkmode ? "dark" : "light";
    return out;
}

function fileUrl(path) {
    if (typeof path !== "string")
        return null;
    var p = path.trim();
    if (!p)
        return null;
    if (p.indexOf("file://") === 0)
        p = p.slice("file://".length);
    if (p.charAt(0) !== "/")
        return null;
    return "file://" + p.split("/").map(encodeURIComponent).join("/");
}

// Freedesktop-style weather icon names for OpenWeatherMap condition codes.
// The caller may pass an explicit icon instead.
function weatherIconForCode(wCode) {
    var code = Number(wCode);
    if (!isFinite(code) || code <= 0)
        return "weather-many-clouds";
    if (code >= 200 && code < 300)
        return "weather-storm";
    if (code >= 300 && code < 400)
        return "weather-showers-scattered";
    if (code >= 500 && code < 600)
        return "weather-rain";
    if (code >= 600 && code < 700)
        return "weather-snow";
    if (code >= 700 && code < 800)
        return "weather-fog";
    if (code === 800)
        return "weather-clear";
    return "weather-many-clouds";
}

function cleanText(value, maxLen) {
    if (typeof value !== "string")
        return "";
    // Drop control characters, collapse whitespace, cap length.
    var s = value.replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim();
    if (s.length > maxLen)
        s = s.slice(0, maxLen).trim();
    return s;
}

function buildWeather(input) {
    if (!input)
        return null;
    if (input.tempC === null || input.tempC === undefined || input.tempC === "")
        return null;
    var tempC = Number(input.tempC);
    if (!isFinite(tempC))
        return null;
    var condition = cleanText(input.condition, 60);
    var icon = cleanText(input.icon, 60) || weatherIconForCode(input.wCode);
    return { tempC: Math.round(tempC), condition: condition, icon: icon };
}

function pctOrNull(value) {
    if (value === null || value === undefined || value === "")
        return null;
    var n = Number(value);
    if (!isFinite(n))
        return null;
    return Math.max(0, Math.min(100, Math.round(n)));
}

function buildResources(input) {
    var src = input || {};
    return {
        cpuPct: pctOrNull(src.cpuPct),
        memPct: pctOrNull(src.memPct),
        batteryPct: pctOrNull(src.batteryPct),
        diskPct: pctOrNull(src.diskPct)
    };
}

function buildTimer(input, nowSec) {
    if (!input)
        return null;
    var ends = Math.floor(Number(input.endsAtEpochSec));
    if (!isFinite(ends) || ends <= nowSec)
        return null;
    var label = cleanText(input.label, 40) || "Countdown";
    return { endsAtEpochSec: ends, label: label };
}

function buildPrimaryScreen(input) {
    if (!input)
        return null;
    var name = cleanText(input.name, 64);
    if (!name)
        return null;
    var w = Math.floor(Number(input.width));
    var h = Math.floor(Number(input.height));
    return {
        name: name,
        width: isFinite(w) && w > 0 ? w : 0,
        height: isFinite(h) && h > 0 ? h : 0
    };
}

function buildSnapshot(input, nowSec) {
    var src = input || {};
    var now = Math.floor(Number(nowSec));
    if (!isFinite(now))
        now = Math.floor(Date.now() / 1000);
    var blurredUrl = fileUrl(src.wallpaperBlurred);
    if (blurredUrl && Number.isSafeInteger(src.wallpaperBlurRevision) && src.wallpaperBlurRevision > 0)
        blurredUrl += "?v=" + src.wallpaperBlurRevision;
    return {
        schema: SCHEMA,
        generatedAtEpochSec: now,
        writtenAt: new Date(now * 1000).toISOString(),
        staleAfterSec: STALE_AFTER_SEC,
        palette: buildPalette(src.palette, src.darkmode),
        wallpaper: {
            blurred: blurredUrl,
            sharp: fileUrl(src.wallpaperSharp)
        },
        primaryScreen: buildPrimaryScreen(src.primaryScreen),
        weather: buildWeather(src.weather),
        resources: buildResources(src.resources),
        timer: buildTimer(src.timer, now)
    };
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = {
        PALETTE_ROLES: PALETTE_ROLES,
        SCHEMA: SCHEMA,
        STALE_AFTER_SEC: STALE_AFTER_SEC,
        normalizeHex: normalizeHex,
        buildPalette: buildPalette,
        fileUrl: fileUrl,
        weatherIconForCode: weatherIconForCode,
        buildWeather: buildWeather,
        buildResources: buildResources,
        buildTimer: buildTimer,
        buildPrimaryScreen: buildPrimaryScreen,
        buildSnapshot: buildSnapshot
    };
}
