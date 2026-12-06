import QtQuick
import qs
import qs.components
import qs.services

// one song's row in the music panel (an open album, list or playlist, search results): number or the playing mark,
// title over artist, the length. The playing row is a white pill, like a tile that is on. Under the pointer: Spotify's
// heart and play next (spotify:track: only), + to a list or − out of this one (g.list); a song some list holds shows a
// tick there otherwise. Its own file: an inline component breaks hot reload
Rectangle {
    id: row

    required property var t      // the song: path, title, artist, track, dur
    required property var g      // its group: tracks, list
    property string no           // what the number column shows: "07", "·"
    property string now          // the playing song's path
    property bool playing        // what plays is not paused: a speaker, else a pause mark
    property var listed: ({})
    property var liked: ({})
    signal picked(int i)         // index in g.tracks
    signal add(var paths, string what)
    signal drop(int i)
    signal queued(string path)
    signal hearted(string path, bool on)

    readonly property bool cur: t.path === now
    readonly property bool isList: g.list !== undefined
    readonly property bool spot: String(t.path).startsWith("spotify:track:")
    // by path, not indexOf: the model hands out copies of the objects, indexOf is always -1
    function at() { return Math.max(0, g.tracks.findIndex(x => x.path === t.path)); }

    height: 52
    radius: Theme.corner(22)
    color: cur ? Theme.fg : rh.hovered ? Theme.s2 : "transparent"

    Item {
        id: num
        x: 8
        width: 30
        height: parent.height
        Icon { anchors.centerIn: parent; visible: row.cur; text: row.playing ? "\u{F057E}" : "\u{F03E4}"; font.pixelSize: 16; color: Theme.ink }
        Lb { anchors.centerIn: parent; visible: !row.cur; px: 10; text: row.no }
    }
    Column {
        anchors { left: num.right; leftMargin: 10; right: spotBtns.left; rightMargin: 10; verticalCenter: parent.verticalCenter }
        spacing: 1
        Text {
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: row.t.title
            font { family: Theme.ui; pixelSize: 14; weight: row.cur ? Font.DemiBold : Font.Normal }
            color: row.cur ? Theme.ink : Theme.fg
        }
        Text {
            width: parent.width
            visible: !!row.t.artist
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: row.t.artist ?? ""
            font { family: Theme.ui; pixelSize: 12 }
            color: row.cur ? Theme.ink : Theme.grey
        }
    }
    Row {
        id: spotBtns
        anchors { right: pick.left; rightMargin: 2; verticalCenter: parent.verticalCenter }
        visible: row.spot
        width: row.spot ? implicitWidth : 0
        spacing: 2
        MusicRowBtn {
            id: heart
            icon: on ? "\u{F02D1}" : "\u{F02D5}"
            on: !!row.liked[row.t.path]
            shown: rh.hovered
            cur: row.cur
            onClicked: row.hearted(row.t.path, !on)
        }
        MusicRowBtn {
            id: nextBtn
            icon: "\u{F0412}"
            shown: rh.hovered
            cur: row.cur
            onClicked: row.queued(row.t.path)
        }
    }
    Item {
        id: pick
        anchors { right: len.left; rightMargin: 6; verticalCenter: parent.verticalCenter }
        width: 28
        height: 28
        Rectangle {
            anchors.fill: parent
            radius: 14
            visible: rh.hovered
            color: pickTap.pressed ? (row.cur ? Theme.ink : Theme.fg) : pickHov.hovered ? Theme.s3 : "transparent"
            Icon {
                anchors.centerIn: parent
                text: row.isList ? "\u{F0374}" : "\u{F0415}"
                font.pixelSize: 16
                color: pickTap.pressed ? (row.cur ? Theme.fg : Theme.ink) : row.cur ? Theme.ink : Theme.grey
            }
        }
        TapHandler {
            id: pickTap
            enabled: rh.hovered
            onTapped: row.isList ? row.drop(row.at()) : row.add([row.t.path], row.t.title)
        }
        // inside a list every song is in one: no tick there
        Icon {
            anchors.centerIn: parent
            visible: !rh.hovered && !row.isList && !!row.listed[row.t.path]
            text: "\u{F012C}"
            font.pixelSize: 16
            color: row.cur ? Theme.ink : Theme.accent
        }
        HoverHandler { id: pickHov; cursorShape: Qt.PointingHandCursor }
    }
    Lb {
        id: len
        anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
        width: 34
        horizontalAlignment: Text.AlignRight
        px: 10
        text: row.t.dur ? Media.time(row.t.dur) : ""
        color: row.cur ? Theme.ink : Theme.grey
    }
    // a tap on a button is theirs: every handler here sees it, and the song would play too
    TapHandler {
        onTapped: e => {
            for (const b of [pick, heart, nextBtn]) if (b.visible && b.contains(b.mapFromItem(row, e.position))) return;
            row.picked(row.at());
        }
    }
    HoverHandler { id: rh; cursorShape: Qt.PointingHandCursor }
}
