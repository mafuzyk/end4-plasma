/*
    SPDX-FileCopyrightText: end4 contributors

    SPDX-License-Identifier: GPL-3.0-or-later

    Shell snapshot reader for the end4 lockscreen theme (spec 2.2).

    Read the same user's <GenericDataLocation>/end4-pC/greeter/snapshot.ini
    through QtCore.Settings, without enabling local XHR. The snapshot
    never carries media (live MPRIS only), notifications or credentials.

    Fields consumed (schema 1): palette (role set or null),
    wallpaper.blurred / wallpaper.sharp, primaryScreen.name, weather
    {tempC, condition, icon}, resources {cpuPct, memPct, batteryPct,
    diskPct}, timer {endsAtEpochSec, label}. Freshness: writtenAt age
    must be within staleAfterSec (default 120s) for palette and aux
    widgets to be used; stale data hides widgets, never fakes them.
*/

pragma Singleton

import QtQuick
import QtCore

QtObject {
    id: paletteRoot

    // Greeter-provided wallpaper package, wired in by LockScreenUi.
    property var wallpaper: null

    readonly property string greeterDataDir: StandardPaths.writableLocation(StandardPaths.GenericDataLocation)
                                             + "/end4-pC/greeter/"
    readonly property Settings snapshotReader: Settings {
        location: paletteRoot.greeterDataDir + "snapshot.ini"
    }
    readonly property Settings fixtureReader: Settings {
        location: paletteRoot.greeterDataDir + "test-state.ini"
    }

    property bool snapshotLoaded: false
    property bool snapshotFresh: false
    property bool blurredFailed: false
    property var palette: null
    property var weather: null
    property var resources: null
    property var timerData: null
    property string blurredUrl: ""
    property string sharpUrl: ""
    property string primaryScreenName: ""

    readonly property string source: snapshotLoaded ? "snapshot" : "kirigami"

    // Display-only fixture controls; no access to the authenticator.
    property string testState: ""
    property bool geometryEnabled: false

    function loadTestState() {
        fixtureReader.sync();
        testState = String(fixtureReader.value("state", ""));
        geometryEnabled = String(fixtureReader.value("geometry", "")) === "1";
    }

    // Per-screen primary claim for IC2 fallback when the snapshot
    // does not name a primary output: first instance to complete
    // claims the cluster (singleton is shared across instances).
    property bool primaryClaimed: false
    property string claimedScreenName: ""
    function claimPrimary(screenName) {
        if (!primaryClaimed) {
            primaryClaimed = true;
            claimedScreenName = screenName;
            return true;
        }
        return claimedScreenName === screenName;
    }

    function localWallpaper(value) {
        return typeof value === "string" && value.startsWith("file:///") ? value : "";
    }

    function loadSnapshot() {
        loadTestState();
        snapshotReader.sync();
        var doc = null;
        try {
            var encoded = snapshotReader.value("payload", "");
            if (typeof encoded === "string" && encoded.length <= 32768)
                doc = JSON.parse(decodeURIComponent(encoded));
        } catch (e) {
            // A missing or malformed snapshot is never a blocker for locking.
        }

        snapshotLoaded = !!doc && doc.schema === 1;
        var age = snapshotLoaded ? Date.now() - Date.parse(doc.writtenAt) : Infinity;
        var ttl = snapshotLoaded ? Math.min(120, doc.staleAfterSec ?? 120) : 0;
        snapshotFresh = snapshotLoaded && age >= -5000 && age <= ttl * 1000;
        var nextBlurred = snapshotLoaded ? localWallpaper(doc.wallpaper?.blurred) : "";
        if (blurredUrl !== nextBlurred)
            blurredFailed = false;
        blurredUrl = nextBlurred;
        sharpUrl = snapshotLoaded ? localWallpaper(doc.wallpaper?.sharp) : "";
        if (!paletteRoot.snapshotFresh || !doc.palette || typeof doc.palette !== "object")
            palette = null;
        else
            palette = doc.palette;
        if (geometryEnabled && snapshotLoaded)
            console.log("END4IC1 snapshot loaded fresh=" + snapshotFresh
                        + " variant=" + (palette?.variant || "fallback")
                        + " blurred=" + !!blurredUrl + " sharp=" + !!sharpUrl);
        primaryScreenName = snapshotFresh ? (doc.primaryScreen?.name || "") : "";
        weather = snapshotFresh ? (doc.weather || null) : null;
        resources = snapshotFresh ? (doc.resources || null) : null;
        timerData = snapshotFresh ? (doc.timer || null) : null;
    }
}
