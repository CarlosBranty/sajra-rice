import QtQuick
import qs
import qs.components

// a card in the music panel's search results (an artist, album or playlist found on Spotify): cover, name, what it
// is; a tap plays it. Its own file: an inline component breaks hot reload
Rectangle {
    id: root

    required property var g
    signal picked

    width: 120
    height: col.height + 20
    radius: Theme.corner(22)
    color: tap.pressed ? Theme.s3 : hov.hovered ? Theme.s2 : "transparent"
    Behavior on color { ColorAnimation { duration: Theme.t / 2 } }

    Column {
        id: col
        x: 10
        y: 10
        width: parent.width - 20
        spacing: 6
        Item {
            width: parent.width
            height: width
            Art { anchors.fill: parent; step: 3; url: root.g.art }
            // the play mark shows under the pointer, as on Spotify's cards
            Rectangle {
                anchors { right: parent.right; bottom: parent.bottom }
                width: 34
                height: 34
                radius: 17
                visible: hov.hovered
                color: Theme.accent
                Icon { anchors.centerIn: parent; text: "\u{F040A}"; font.pixelSize: 18; color: Theme.on(Theme.accent) }
            }
        }
        Text {
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: root.g.name
            font { family: Theme.ui; pixelSize: 13; weight: Font.DemiBold }
            color: Theme.fg
        }
        Lb { width: parent.width; elide: Text.ElideRight; px: 9; text: root.g.sub }
    }
    TapHandler { id: tap; onTapped: root.picked() }
    HoverHandler { id: hov; cursorShape: Qt.PointingHandCursor }
}
