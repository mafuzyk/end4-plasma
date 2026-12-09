import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import ".."
import "../plasmaSettings.js" as PlasmaCatalog

ContentPage {
    id: page
    forceWidth: true
    baseWidth: Math.max(0, Math.min(1080, page.width - 32))

    readonly property var shapePool: [
        MaterialShape.Shape.Cookie6Sided,
        MaterialShape.Shape.Pill,
        MaterialShape.Shape.Clover4Leaf,
        MaterialShape.Shape.Gem,
        MaterialShape.Shape.SoftBurst
    ]

    function tr(text) {
        return Translation.tr(text);
    }

    function sectionCards(list) {
        return list.map((item, idx) => Object.assign({}, item, {
            shape: page.shapePool[idx % page.shapePool.length]
        }));
    }

    component PlasmaNativeTile: DashboardPlasmaCard {
        required property var modelData
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.topMargin: 4
        domain: modelData.domain ?? "desktops"
        title: modelData.title
        subtitle: modelData.subtitle ?? ""
        icon: modelData.icon
        kcm: modelData.kcm ?? ""
        tileShape: modelData.shape
    }

    component PlasmaSection: ContentSection {
        id: sec
        property var items: []
        titleColor: Appearance.colors.readableOn(
            Appearance.colors.uiBackgroundSolid(), Appearance.colors.colOnSecondaryContainer)
        readonly property var nativeItems: items.filter(item => item.type === "plasma")

        Repeater {
            model: sec.nativeItems.slice(0, 1)
            delegate: PlasmaNativeTile {}
        }

        GridLayout {
            id: linksGrid
            readonly property var links: sec.items.filter(item => item.type === "kde")
            Layout.fillWidth: true
            Layout.topMargin: visible ? 4 : 0
            columns: Math.min(links.length || 1, width >= 700 ? 3 : width >= 480 ? 2 : 1)
            columnSpacing: 8
            rowSpacing: 8
            visible: links.length > 0

            Repeater {
                model: linksGrid.links
                delegate: DashboardKdeLinkCard {
                    required property var modelData
                    // An odd last shortcut fills its row instead of leaving a hole.
                    required property int index
                    Layout.columnSpan: index === linksGrid.links.length - 1 && index % linksGrid.columns === 0
                        ? linksGrid.columns : 1
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    title: modelData.title
                    subtitle: modelData.subtitle ?? ""
                    icon: modelData.icon
                    kcm: modelData.kcm ?? ""
                    tileShape: modelData.shape
                }
            }
        }
        Repeater {
            model: sec.nativeItems.slice(1)
            delegate: PlasmaNativeTile {}
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        spacing: 20

        PlasmaSection {
            icon: "desktop_windows"
            shape: MaterialShape.Shape.Cookie6Sided
            title: Translation.tr("Workspaces & input")
            items: page.sectionCards(PlasmaCatalog.cards(page.tr))
        }

        PlasmaSection {
            icon: "bedtime"
            shape: MaterialShape.Shape.Pill
            title: Translation.tr("Idle & power")
            items: page.sectionCards(PlasmaCatalog.powerCards(page.tr))
        }

        PlasmaSection {
            icon: "display_settings"
            shape: MaterialShape.Shape.Clover4Leaf
            title: Translation.tr("Windows & display")
            items: page.sectionCards(PlasmaCatalog.windowCards(page.tr))
        }
    }
}
