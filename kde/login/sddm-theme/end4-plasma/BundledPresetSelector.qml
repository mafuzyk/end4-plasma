import QtQuick
import Qt.labs.folderlistmodel

// Never opens either marker. The optional root-owned directory predefines
// both names. The opted-in user can flip read permission on "light", not
// replace an entry, name a wallpaper, or supply any bytes to the greeter.
FolderListModel {
    id: root
    folder: "file:///var/lib/end4-plasma-sddm-preset"
    nameFilters: ["enabled", "light"]
    showDirs: false
    showOnlyReadable: true
    readonly property bool ready: status === FolderListModel.Ready
    readonly property bool enabledFlag: ready && count >= 1 && get(0, "fileName") === "enabled"
    readonly property bool lightSelected: enabledFlag && count === 2 && get(1, "fileName") === "light"
}
