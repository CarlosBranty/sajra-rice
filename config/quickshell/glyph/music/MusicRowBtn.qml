import QtQuick
import qs
import qs.components

// a small round button on a song's row (MusicTrack) and in the playing bar: drawn only under the pointer, or always when `on` (a liked
// song's heart); `cur` is the playing row, drawn inverted
Item {
    id: root

    property string icon
    property bool shown          // the row is under the pointer
    property bool on             // stays visible, in the accent colour
    property bool cur
    signal clicked

    width: 28
    height: 28

    Rectangle {
        anchors.fill: parent
        radius: 14
        visible: root.shown || root.on
        color: tap.pressed ? (root.cur ? Theme.ink : Theme.fg) : hov.hovered ? Theme.s3 : "transparent"
        Icon {
            anchors.centerIn: parent
            text: root.icon
            font.pixelSize: 16
            color: tap.pressed ? (root.cur ? Theme.fg : Theme.ink) : root.on ? (root.cur ? Theme.ink : Theme.accent) : root.cur ? Theme.ink : Theme.grey
        }
    }
    TapHandler { id: tap; enabled: root.shown || root.on; onTapped: root.clicked() }
    HoverHandler { id: hov; cursorShape: Qt.PointingHandCursor }
}
