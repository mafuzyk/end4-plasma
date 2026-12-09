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

    component PlasmaSection: ContentSection {
        id: sec
        property var items: []

        GridLayout {
            Layout.fillWidth: true
            columns: page.width < 680 ? 1 : 2
            columnSpacing: 12
            rowSpacing: 12

            Repeater {
                model: sec.items
                delegate: Loader {
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    // The card reports its own content height (header + rows +
                    // status). Shallow domains stay compact instead of
                    // stretching into empty blocks; deep ones never clip.
                    Layout.preferredHeight: Math.max(120, item?.implicitHeight ?? 0)
                    sourceComponent: modelData.type === "plasma" ? plasmaCardComp : kdeLinkComp

                    Component {
                        id: plasmaCardComp
                        DashboardPlasmaCard {
                            anchors.fill: parent
                            domain: modelData.domain ?? "desktops"
                            title: modelData.title
                            subtitle: modelData.subtitle ?? ""
                            icon: modelData.icon
                            kcm: modelData.kcm ?? ""
                            tileShape: modelData.shape
                        }
                    }

                    Component {
                        id: kdeLinkComp
                        DashboardKdeLinkCard {
                            anchors.fill: parent
                            title: modelData.title
                            subtitle: modelData.subtitle ?? ""
                            icon: modelData.icon
                            kcm: modelData.kcm ?? ""
                            tileShape: modelData.shape
                        }
                    }
                }
            }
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
