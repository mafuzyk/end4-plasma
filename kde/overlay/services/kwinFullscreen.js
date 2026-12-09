// KWin desktops are global, but windows are visible on one output. Both
// the bar and screen corners must use the same definition of visibility.
function visibleOn(window, workspace) {
    return !!workspace && !!workspace.output && window.minimized !== true
        && window.output === workspace.output
        && (window.sticky === true || window.workspaceId === workspace.id);
}

function fullscreenOnMonitor(windows, workspaces, monitorName) {
    const workspace = (workspaces || []).find(w => w.output === monitorName && w.is_active);
    return (windows || []).some(w => w.fullscreen === true && visibleOn(w, workspace));
}

function barWindow(windows, workspace, activeWindowId) {
    let largest = null;
    for (const w of windows || []) {
        if (!visibleOn(w, workspace))
            continue;
        if (activeWindowId && w.id === activeWindowId)
            return w;
        if (!largest || w.width * w.height > largest.width * largest.height)
            largest = w;
    }
    return largest;
}

if (typeof module !== "undefined" && module.exports)
    module.exports = { fullscreenOnMonitor, barWindow };
