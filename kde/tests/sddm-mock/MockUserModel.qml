import QtQuick

// One-user model by default (matches the mockups). The harness can
// append() more users and set count-driven states before capture.
ListModel {
    property int lastIndex: 0
    property string lastUser: "stars"
    property int disableAvatarsThreshold: 10

    ListElement {
        name: "stars"
        realName: "stars"
        icon: ""
    }
}
