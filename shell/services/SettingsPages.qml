pragma Singleton

import QtQuick
import Quickshell

Singleton {
    id: root

    readonly property string pagesDir: "modules/ii/settings/pages/"

    readonly property var pages: {
        const list = [
            { id: "quick",     name: Translation.tr("Quick"),     icon: "instant_mix",    file: "QuickConfig.qml" },
            { id: "general",   name: Translation.tr("General"),   icon: "browse",         file: "GeneralConfig.qml" },
            { id: "bar",       name: Translation.tr("Bar"),       icon: "toast",          iconRotation: 180, file: "BarConfig.qml" },
            { id: "desktop",   name: Translation.tr("Desktop"),   icon: "texture",        file: "BackgroundConfig.qml" },
            { id: "interface", name: Translation.tr("Interface"), icon: "bottom_app_bar", file: "InterfaceConfig.qml" },
            { id: "services",  name: Translation.tr("Services"),  icon: "settings",       file: "ServicesConfig.qml" },
        ];
        if (WM.compositor === "kwin") {
            list.push({ id: "plasma", name: Translation.tr("Plasma"), icon: "desktop_windows", file: "PlasmaConfig.qml" });
        }
        list.push({ id: "about", name: Translation.tr("About"), icon: "info", file: "About.qml" });
        return list.map(page => Object.assign({}, page, {
            component: Qt.resolvedUrl("../" + root.pagesDir + page.file),
            path: root.pagesDir + page.file
        }));
    }

    function byId(id) {
        return root.pages.find(page => page.id === id) ?? null;
    }
}
