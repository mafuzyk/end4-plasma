.pragma library

/**
 * Monitor selection helpers shared by the bar and background settings.
 *
 * An empty saved list means "all screens". A non-empty list is an explicit
 * selection and may contain names that are not connected right now; those
 * names are preserved until the user removes them.
 */

function namesFor(connectedNames, savedScreenList) {
    const names = [];
    const seen = ({});

    function add(name) {
        if (typeof name !== "string" || name.length === 0 || seen[name])
            return;
        seen[name] = true;
        names.push(name);
    }

    for (const name of (connectedNames ?? []))
        add(name);
    for (const name of (savedScreenList ?? []))
        add(name);
    return names;
}

function visible(connectedNames, savedScreenList) {
    const connected = connectedNames ?? [];
    const saved = savedScreenList ?? [];
    return connected.length > 1 || saved.length > 0;
}

function isSelected(savedScreenList, name) {
    const saved = savedScreenList ?? [];
    return saved.length === 0 || saved.indexOf(name) >= 0;
}

function toggle(connectedNames, savedScreenList, name) {
    if (typeof name !== "string" || name.length === 0)
        return Array.prototype.slice.call(savedScreenList ?? []);

    const saved = savedScreenList ?? [];
    // With "All" active, turning one screen off starts from the connected set.
    let list = saved.length === 0
        ? Array.prototype.slice.call(connectedNames ?? [])
        : Array.prototype.slice.call(saved);

    const index = list.indexOf(name);
    if (index >= 0)
        list.splice(index, 1);
    else
        list.push(name);
    // Removing the last selected screen yields [] ("All"). This is legacy
    // behaviour: [] is the only representation for "no restriction", so the
    // final removal falls back to All instead of an empty selection.
    return list;
}
