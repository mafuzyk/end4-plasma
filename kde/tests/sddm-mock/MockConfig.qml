import QtQuick

// Stand-in for the greeter `config` object (theme.conf [General]).
// Lowercase names: QML forbids declaring capitalized properties;
// LoginScreen.cfg() accepts both spellings.
QtObject {
    property string colorScheme: "dark"
    property string wallpaper: ""
    property real scale: 1.0
    property string hostName: ""
}
