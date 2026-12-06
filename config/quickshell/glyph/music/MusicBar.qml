import QtQuick
import Quickshell.Services.Mpris
import qs
import qs.components
import qs.services

// the music panel's playing bar, along its bottom: what plays, Spotify (sp, from musica-spotify now: Soloist here or
// another device) or an MPRIS player (pl: our mpv, else whatever plays). Cover, song and heart on the left; shuffle ·
// previous · play · next · repeat over the bar (tap to seek) in the middle; volume, the devices (a list pops up above,
// tap one to move playback there) and the queue toggle on the right. Its controls go out as signals: the panel runs
// them (musica-spotify do / transfer / like)
Item {
    id: root

    property MprisPlayer pl
    property real plPos              // s, the panel's poll of pl.position
    property bool spot               // show Spotify rather than pl
    property var sp: ({})            // musica-spotify now
    property real spPos              // ms, moving on between polls
    property var devices: []
    property var liked: ({})
    property bool showDevices: false
    property bool queueOpen          // the panel shows the queue

    signal spDo(string action, string arg)
    signal spLike(string uri, bool on)
    signal spTransfer(string id)
    signal devicesWanted
    signal queueToggled

    readonly property string title: spot ? (sp.title ?? "") : (pl?.trackTitle ?? "")
    readonly property string artist: spot ? (sp.artist ?? "") : (pl?.trackArtist ?? "")
    readonly property string from: spot ? (sp.ctxName ? `from ${sp.ctxName}` : sp.album ?? "") : (pl?.trackAlbum || pl?.identity || "")
    readonly property string art: spot ? (sp.art ?? "") : (pl?.trackArtUrl ?? "")
    readonly property bool playing: spot ? !!sp.playing : (pl?.isPlaying ?? false)
    readonly property real len: spot ? (sp.dur ?? 0) / 1000 : (pl?.length ?? 0)       // s
    readonly property real at: spot ? spPos / 1000 : plPos                            // s
    readonly property bool canSeek: spot ? !!sp.uri : (pl?.canSeek ?? false)
    readonly property bool shuffleOn: spot ? !!sp.shuffle : (pl?.shuffle ?? false)
    readonly property string repeat: spot ? (sp.repeat ?? "off")
        : pl?.loopState === MprisLoopState.Track ? "track" : pl?.loopState === MprisLoopState.Playlist ? "context" : "off"
    readonly property real volume: spot ? (sp.volume ?? 0) / 100 : (pl?.volume ?? 0)
    readonly property bool hasVolume: spot ? !!sp.uri : (pl?.volumeSupported ?? false)

    function toggle() { if (spot) spDo("toggle", ""); else pl?.togglePlaying(); }
    function prev() { if (spot) spDo("prev", ""); else pl?.previous(); }
    function next() { if (spot) spDo("next", ""); else pl?.next(); }
    function seek(f) {
        if (spot) spDo("seek", String(Math.round(f * len * 1000)));
        else if (pl) pl.position = f * len;
    }
    function shuffle() {
        if (spot) spDo("shuffle", shuffleOn ? "off" : "on");
        else if (pl) pl.shuffle = !pl.shuffle;
    }
    // off → the whole list → this song → off
    function cycleRepeat() {
        const n = ({ off: "context", context: "track", track: "off" })[repeat];
        if (spot) spDo("repeat", n);
        else if (pl) pl.loopState = n === "context" ? MprisLoopState.Playlist : n === "track" ? MprisLoopState.Track : MprisLoopState.None;
    }
    function setVolume(f) {
        f = Math.max(0, Math.min(1, f));
        if (spot) spDo("volume", String(Math.round(f * 100)));
        else if (pl) pl.volume = f;
    }

    readonly property string spUri: String(sp.uri ?? "")
    onSpotChanged: if (!spot) showDevices = false

    height: 92

    Rectangle {
        anchors.fill: parent
        radius: Theme.corner(28)
        color: Theme.s2
    }

    // left: cover, song, heart
    Item {
        anchors { left: parent.left; leftMargin: 16; right: mid.left; rightMargin: 16; top: parent.top; bottom: parent.bottom }
        Art { id: cover; anchors.verticalCenter: parent.verticalCenter; width: 56; height: 56; step: 2; url: root.art }
        Column {
            anchors { left: cover.right; leftMargin: 12; right: heart.left; rightMargin: 6; verticalCenter: parent.verticalCenter }
            spacing: 2
            Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: root.title || "Nothing on"; font { family: Theme.ui; pixelSize: 15; weight: Font.DemiBold } color: Theme.fg }
            Text { width: parent.width; visible: !!root.artist; elide: Text.ElideRight; textFormat: Text.PlainText; text: root.artist; font { family: Theme.ui; pixelSize: 13 } color: Theme.grey }
            Lb { width: parent.width; elide: Text.ElideRight; px: 9; visible: !!root.from; text: root.from }
        }
        MusicRowBtn {
            id: heart
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            visible: root.spot && root.spUri.startsWith("spotify:track:")
            width: visible ? 28 : 0
            on: !!root.liked[root.spUri]
            shown: true
            icon: on ? "\u{F02D1}" : "\u{F02D5}"
            onClicked: root.spLike(root.spUri, !on)
        }
    }

    // middle: the controls over the bar
    Item {
        id: mid
        anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; bottom: parent.bottom }
        width: 280
        Row {
            id: ctl
            anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: 10 }
            spacing: 18
            MusicRowBtn {
                anchors.verticalCenter: parent.verticalCenter
                shown: true
                icon: "\u{F049D}"
                on: root.shuffleOn
                onClicked: root.shuffle()
            }
            Icon { anchors.verticalCenter: parent.verticalCenter; text: "\u{F04AE}"; font.pixelSize: 22; color: Theme.fg; TapHandler { onTapped: root.prev() } HoverHandler { cursorShape: Qt.PointingHandCursor } }
            Rectangle {
                width: 44
                height: 44
                radius: 22
                color: Theme.accent
                Icon { anchors.centerIn: parent; text: root.playing ? "\u{F03E4}" : "\u{F040A}"; color: Theme.on(Theme.accent); font.pixelSize: 22 }
                TapHandler { onTapped: root.toggle() }
                HoverHandler { cursorShape: Qt.PointingHandCursor }
            }
            Icon { anchors.verticalCenter: parent.verticalCenter; text: "\u{F04AD}"; font.pixelSize: 22; color: Theme.fg; TapHandler { onTapped: root.next() } HoverHandler { cursorShape: Qt.PointingHandCursor } }
            MusicRowBtn {
                anchors.verticalCenter: parent.verticalCenter
                shown: true
                icon: root.repeat === "track" ? "\u{F0458}" : "\u{F0456}"
                on: root.repeat !== "off"
                onClicked: root.cycleRepeat()
            }
        }
        Lb { id: atL; anchors { left: parent.left; verticalCenter: bar.verticalCenter } width: 40; px: 9; text: Media.time(root.at) }
        Lb { id: lenL; anchors { right: parent.right; verticalCenter: bar.verticalCenter } width: 40; horizontalAlignment: Text.AlignRight; px: 9; text: root.len > 0 ? Media.time(root.len) : "" }
        Item {
            id: bar
            anchors { left: atL.right; leftMargin: 6; right: lenL.left; rightMargin: 6; top: ctl.bottom; topMargin: 6 }
            height: 18
            Seg { anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter } height: 5; n: 30; f: root.len > 0 ? root.at / root.len : 0 }
            TapHandler { enabled: root.canSeek && root.len > 0; onTapped: e => root.seek(e.position.x / bar.width) }
            HoverHandler { cursorShape: root.canSeek ? Qt.PointingHandCursor : Qt.ArrowCursor }
        }
    }

    // right: volume (tap or drag along it), devices, queue
    Row {
        anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
        spacing: 8
        Icon { anchors.verticalCenter: parent.verticalCenter; visible: root.hasVolume; text: root.volume > 0 ? "\u{F057E}" : "\u{F0581}"; font.pixelSize: 16; color: Theme.grey }
        Item {
            id: vol
            anchors.verticalCenter: parent.verticalCenter
            visible: root.hasVolume
            width: 76
            height: 22
            property real drag: -1
            Seg { anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter } height: 5; n: 10; f: vol.drag >= 0 ? vol.drag : root.volume }
            DragHandler {
                target: null
                xAxis.enabled: true
                yAxis.enabled: false
                onCentroidChanged: if (active) vol.drag = Math.max(0, Math.min(1, centroid.position.x / vol.width))
                onActiveChanged: if (!active && vol.drag >= 0) { root.setVolume(vol.drag); vol.drag = -1; }
            }
            TapHandler { onTapped: e => root.setVolume(e.position.x / vol.width) }
            HoverHandler { cursorShape: Qt.PointingHandCursor }
        }
        Item { width: 2; height: 1 }
        MusicBtn {
            id: devBtn
            anchors.verticalCenter: parent.verticalCenter
            visible: root.spot
            size: 34
            icon: "\u{F04C3}"
            on: root.showDevices
            onClicked: { root.showDevices = !root.showDevices; if (root.showDevices) root.devicesWanted(); }
        }
        MusicBtn {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.spot || root.queueOpen
            size: 34
            icon: "\u{F0CB8}"
            on: root.queueOpen
            onClicked: root.queueToggled()
        }
    }

    // Spotify: the devices, popped up above the bar; a tap on one moves playback there
    Rectangle {
        visible: root.spot && root.showDevices
        anchors { right: parent.right; bottom: parent.top; bottomMargin: 8 }
        width: 260
        height: dCol.height + 24
        radius: Theme.corner(24)
        color: Theme.s2
        border { width: 1; color: Theme.s3 }
        MouseArea { anchors.fill: parent } // a click on its empty space stays on it
        Column {
            id: dCol
            x: 12
            y: 12
            width: parent.width - 24
            spacing: 2
            Lb { x: 6; width: parent.width - 12; elide: Text.ElideRight; px: 9; text: `playing on ${root.sp.device ?? ""}`; bottomPadding: 6 }
            Repeater {
                model: root.devices
                Rectangle {
                    id: dRow
                    required property var modelData
                    width: dCol.width
                    height: 40
                    radius: Theme.corner(20)
                    color: dTap.pressed ? Theme.fg : dHov.hovered ? Theme.s3 : "transparent"
                    Icon { id: dMark; x: 10; anchors.verticalCenter: parent.verticalCenter; text: dRow.modelData.type === "Smartphone" ? "\u{F011C}" : dRow.modelData.type === "Computer" ? "\u{F0322}" : "\u{F04C3}"; font.pixelSize: 17; color: dTap.pressed ? Theme.ink : dRow.modelData.active ? Theme.accent : Theme.grey }
                    Text {
                        anchors { left: dMark.right; leftMargin: 10; right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        text: dRow.modelData.name
                        font { family: Theme.ui; pixelSize: 14 }
                        color: dTap.pressed ? Theme.ink : dRow.modelData.active ? Theme.accent : Theme.fg
                    }
                    TapHandler { id: dTap; onTapped: { root.spTransfer(dRow.modelData.id); root.showDevices = false; } }
                    HoverHandler { id: dHov; cursorShape: Qt.PointingHandCursor }
                }
            }
            Lb { visible: !root.devices.length; x: 6; px: 9; text: "looking for your devices…"; topPadding: 6; bottomPadding: 6 }
        }
    }
}
