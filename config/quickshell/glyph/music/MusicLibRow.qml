import QtQuick
import qs
import qs.components

// a row of the music panel's library column: small cover, name, what it is. The open one is lit, the one that holds
// what plays has its name in the accent. Its own file: an inline component breaks hot reload
Rectangle {
    id: root

    required property var g
    property string sub          // "playlist · 100 songs"
    property bool selected
    property bool live
    signal picked

    // a local cover is a file path, a server or Spotify one a URL
    readonly property string url: !g.art ? "" : /^https?:\/\//.test(g.art) ? g.art : "file://" + String(g.art).split("/").map(encodeURIComponent).join("/")

    height: 54
    radius: Theme.corner(20)
    color: selected ? Theme.s3 : hov.hovered ? Theme.fade(Theme.s3, 0.5) : "transparent"
    Behavior on color { ColorAnimation { duration: Theme.t / 2 } }

    Art { id: art; x: 7; anchors.verticalCenter: parent.verticalCenter; width: 40; height: 40; step: 2; url: root.url }
    Column {
        anchors { left: art.right; leftMargin: 10; right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
        spacing: 2
        Text {
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: root.g.name
            font { family: Theme.ui; pixelSize: 14; weight: Font.DemiBold }
            color: root.live ? Theme.accent : Theme.fg
        }
        Lb { width: parent.width; elide: Text.ElideRight; px: 9; text: root.sub }
    }
    TapHandler { onTapped: root.picked() }
    HoverHandler { id: hov; cursorShape: Qt.PointingHandCursor }
}
