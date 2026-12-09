import QtQuick
import org.kde.kirigami as Kirigami
import "../lock-theme/end4-plasma/contents/lockscreen"
Rectangle {
    width: 760; height: 240; color: "#473735"
    function i18ndc(a,b,c) {return c}
    property alias hasMedia: media.hasTrack
    property alias auxWidth: aux.implicitWidth
    property bool ready: false
    property string themeMode: "dark"
    function setPalette(mode) {
        themeMode=mode
        End4Palette.palette = mode === "dark"
            ? {variant: "dark", surface: "#733334", onSurface: "#733334", onSurfaceVariant:"#602a2c"}
            : {variant: "light", surface:"#edf4f0", onSurface: "#edf4f0", onSurfaceVariant:"#edf4f0"}
        End4Palette.weather = {tempC:24,condition:"Cloudy", icon:""}
    }
    Component.onCompleted: {setPalette("dark"); ready=true}
    End4AuxSlot { id:aux; x:15; y:12; width:implicitWidth; height:implicitHeight }
    End4PasswordField {objectName: "materialField"; x:430; y:45; width:200; height:44}
    End4MediaControls {id:media; x:15; y:145; width:implicitWidth; height:implicitHeight}
}
