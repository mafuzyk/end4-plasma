pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.modules.common
import qs.services

/**
 * Shared album-cover downloader and ColorQuantizer for background visualizer widgets.
 * Runs only while at least one visible widget needs cover art or a cover palette.
 */
Singleton {
    id: root

    property var coverConsumers: []
    property var paletteConsumers: []

    readonly property bool coverActive: coverConsumers.length > 0
    readonly property bool paletteActive: paletteConsumers.length > 0

    readonly property MprisPlayer activePlayer: MprisController.activePlayer
    readonly property string artUrl: root.coverActive ? (activePlayer?.trackArtUrl ?? "") : ""

    property string downloadedArtUrl: ""
    property string downloadedPath: ""
    property var cachedUrls: ({})

    readonly property string coverUrl: {
        if (!root.coverActive || root.artUrl.length === 0) return "";
        if (root.artUrl.startsWith("file://")) return root.artUrl;
        return (root.downloadedArtUrl === root.artUrl && root.downloadedPath.length > 0)
            ? Qt.resolvedUrl(root.downloadedPath)
            : "";
    }

    readonly property var liftedColors: {
        const quantizer = quantizerLoader.item;
        if (!root.paletteActive || root.coverUrl.length === 0 || !quantizer) return null;
        // The most saturated cover colors, lifted so they read on any wallpaper
        const colors = Array.from(quantizer.colors).sort((a, b) => b.hslSaturation - a.hslSaturation);
        if (colors.length < 3) return null;
        return colors.slice(0, 3).map(c => Qt.hsla(
            Math.max(c.hslHue, 0),
            Math.max(c.hslSaturation, 0.45),
            Math.min(Math.max(c.hslLightness, 0.62), 0.85),
            1
        ));
    }

    function updateList(list, consumer, active) {
        const present = list.includes(consumer);
        if (active === present) return list;
        return active ? list.concat(consumer) : list.filter(item => item !== consumer);
    }

    function setDemand(consumer, needsCover, needsPalette) {
        coverConsumers = updateList(coverConsumers, consumer, needsCover);
        paletteConsumers = updateList(paletteConsumers, consumer, needsPalette);
    }

    onArtUrlChanged: syncCover()
    Component.onCompleted: syncCover()

    function syncCover() {
        const url = root.artUrl;
        if (url.length === 0 || url.startsWith("file://")) {
            root.downloadedArtUrl = "";
            root.downloadedPath = "";
            if (url.length === 0 && coverDownloader.running) {
                coverDownloader.rerun = false;
                coverDownloader.running = false;
            }
            return;
        }
        const path = `${Directories.coverArt}/${Qt.md5(url)}`;
        if (root.cachedUrls[url]) {
            root.downloadedPath = path;
            root.downloadedArtUrl = url;
            return;
        }
        root.downloadedArtUrl = "";
        root.downloadedPath = "";
        if (coverDownloader.running) {
            coverDownloader.rerun = true;
            return;
        }
        coverDownloader.targetUrl = url;
        coverDownloader.targetPath = path;
        coverDownloader.command = [
            "bash", "-c",
            'trap \'rm -f "$1.part"\' EXIT; mkdir -p "$(dirname "$1")" && { [ -s "$1" ] || { curl -sSLf -m 20 "$2" -o "$1.part" && mv -f "$1.part" "$1"; }; } && [ -s "$1" ]',
            "_", path, url
        ];
        coverDownloader.running = true;
    }

    Process {
        id: coverDownloader
        property string targetUrl: ""
        property string targetPath: ""
        property bool rerun: false
        onExited: code => {
            if (code === 0) {
                const next = Object.assign({}, root.cachedUrls);
                next[targetUrl] = true;
                root.cachedUrls = next;
            }
            if (rerun || targetUrl !== root.artUrl) {
                rerun = false;
                root.syncCover();
                return;
            }
            if (code === 0) {
                root.downloadedPath = targetPath;
                root.downloadedArtUrl = targetUrl;
            }
        }
    }

    Loader {
        id: quantizerLoader
        active: root.paletteActive && root.coverUrl.length > 0
        sourceComponent: ColorQuantizer {
            source: root.coverUrl
            depth: 2
            rescaleSize: 64
        }
    }
}
