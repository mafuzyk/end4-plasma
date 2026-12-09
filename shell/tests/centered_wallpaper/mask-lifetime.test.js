// Regression for the centered-wallpaper canvas allocation. Evaluate the
// production QML bindings, not a duplicate of the condition used by the shell.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const qml = fs.readFileSync(path.join(__dirname,
    "../../modules/ii/background/CenteredWallpaper.qml"), "utf8");
const shape = qml.split("id: centeredWallpaperShapeItem")[1];
const mask = shape.split("maskSource: MaterialShape {")[1];

function evaluate(section, property, context) {
    const key = property.replaceAll(".", "\\.");
    const expr = section.match(new RegExp("^\\s*" + key + ": (.+)$", "m"));
    assert.ok(expr, "missing binding for " + property);
    return vm.runInNewContext(expr[1], context);
}

function allocation(enabled, pendingDisable = false) {
    const root = { centeredShapeRenderSize: 2203, centeredWallpaperEnabled: enabled,
        centeredWallpaperConfigEnabled: enabled && !pendingDisable,
        centeredWallpaperPendingDisable: pendingDisable };
    const width = evaluate(shape, "width", { root });
    const height = evaluate(shape, "height", { root, width });
    const centeredWallpaperShapeItem = { width, height };
    return [
        width, height,
        evaluate(mask, "width", { centeredWallpaperShapeItem }),
        evaluate(mask, "height", { centeredWallpaperShapeItem }),
        evaluate(shape, "layer.enabled", { root })
    ];
}

test("disabled wallpaper has no large canvas, mask or texture layer", () => {
    assert.deepEqual(allocation(false), [1, 1, 1, 1, false]);
});

test("enabled wallpaper and its exit animation keep native rendering sizes", () => {
    const native = [2203, 2203, 2203, 2203, true];
    assert.deepEqual(allocation(true), native);
    assert.deepEqual(allocation(true, true), native);
});
