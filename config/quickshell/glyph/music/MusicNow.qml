import QtQuick
import Quickshell.Services.Mpris
import qs
import qs.components
import qs.services

// the music panel's left column: what plays, big. Spotify (sp, from musica-spotify now: Soloist here or another
// device) or an MPRIS player (pl: our mpv, else whatever plays). Cover, song, bar (tap to seek), shuffle · previous ·
// play · next · repeat, volume; for Spotify also the heart, the device it plays on (tap one to move there) and what
// plays next. Its controls go out as signals: the panel runs them (musica-spotify do / transfer / like)
Item {
    id: root

    property MprisPlayer pl
    property real plPos              // s, the panel's poll of pl.position
    property bool spot               // show Spotify rather than pl
    property var sp: ({})            // musica-spotify now
    property real spPos              // ms, moving on between polls
    property var queue: []
    property var devices: []
    property var liked: ({})
    property bool showDevices: false

    signal spDo(string action, string arg)
    signal spLike(string uri, bool on)
    signal spTransfer(string id)
    signal devicesWanted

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

    Rectangle {
        id: card
        width: parent.width
        height: body.height + 32
        radius: Theme.corner(30)
        color: Theme.s2

        Column {
            id: body
            x: 16
            y: 16
            width: parent.width - 32
            spacing: 12

            Art { anchors.horizontalCenter: parent.horizontalCenter; width: Math.min(parent.width, 232); height: width; step: 4; url: root.art }

            Item {
                width: parent.width
                height: words.height
                Column {
                    id: words
                    anchors { left: parent.left; right: heart.left; rightMargin: 8 }
                    spacing: 2
                    Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: root.title || "Nothing on"; font { family: Theme.ui; pixelSize: 19; weight: Font.DemiBold } color: Theme.fg }
                    Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: root.artist; font { family: Theme.ui; pixelSize: 14 } color: Theme.grey }
                    Lb { width: parent.width; elide: Text.ElideRight; px: 10; visible: !!root.from; text: root.from }
                }
                MusicBtn {
                    id: heart
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    visible: root.spot && String(root.sp.uri ?? "").startsWith("spotify:track:")
                    width: visible ? size : 0
                    size: 36
                    readonly property bool liked: !!root.liked[root.sp.uri ?? ""]
                    on: liked
                    icon: liked ? "\u{F02D1}" : "\u{F02D5}"
                    onClicked: root.spLike(root.sp.uri, !liked)
                }
            }

            Item {
                id: bar
                width: parent.width
                height: 26
                Seg { anchors { left: parent.left; right: parent.right; top: parent.top } height: 5; n: 30; f: root.len > 0 ? root.at / root.len : 0 }
                Lb { anchors.bottom: parent.bottom; px: 10; text: Media.time(root.at) }
                Lb { anchors { right: parent.right; bottom: parent.bottom } px: 10; text: root.len > 0 ? Media.time(root.len) : "" }
                TapHandler { enabled: root.canSeek && root.len > 0; onTapped: e => root.seek(e.position.x / bar.width) }
                HoverHandler { cursorShape: root.canSeek ? Qt.PointingHandCursor : Qt.ArrowCursor }
            }

            Item {
                width: parent.width
                height: 56
                MusicBtn { anchors.verticalCenter: parent.verticalCenter; size: 38; icon: "\u{F049D}"; on: root.shuffleOn; onClicked: root.shuffle() }
                Row {
                    anchors.centerIn: parent
                    spacing: 22
                    Icon { anchors.verticalCenter: parent.verticalCenter; text: "\u{F04AE}"; font.pixelSize: 24; color: Theme.fg; TapHandler { onTapped: root.prev() } HoverHandler { cursorShape: Qt.PointingHandCursor } }
                    Rectangle {
                        width: 56
                        height: 56
                        radius: 28
                        color: Theme.accent
                        Icon { anchors.centerIn: parent; text: root.playing ? "\u{F03E4}" : "\u{F040A}"; color: Theme.on(Theme.accent); font.pixelSize: 26 }
                        TapHandler { onTapped: root.toggle() }
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                    }
                    Icon { anchors.verticalCenter: parent.verticalCenter; text: "\u{F04AD}"; font.pixelSize: 24; color: Theme.fg; TapHandler { onTapped: root.next() } HoverHandler { cursorShape: Qt.PointingHandCursor } }
                }
                MusicBtn {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    size: 38
                    icon: root.repeat === "track" ? "\u{F0458}" : "\u{F0456}"
                    on: root.repeat !== "off"
                    onClicked: root.cycleRepeat()
                }
            }

            // volume: tap or drag along the bar
            Item {
                visible: root.hasVolume
                width: parent.width
                height: 22
                Icon { id: vIcon; anchors.verticalCenter: parent.verticalCenter; text: root.volume > 0 ? "\u{F057E}" : "\u{F0581}"; font.pixelSize: 16; color: Theme.grey }
                Item {
                    id: vol
                    anchors { left: vIcon.right; leftMargin: 10; right: parent.right; verticalCenter: parent.verticalCenter }
                    height: 22
                    property real drag: -1
                    Seg { anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter } height: 5; n: 24; f: vol.drag >= 0 ? vol.drag : root.volume }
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
            }

            // Spotify: where it plays; tap to list your devices, a tap on one moves playback there
            Item {
                visible: root.spot
                width: parent.width
                height: 32
                Icon { id: dIcon; anchors.verticalCenter: parent.verticalCenter; text: "\u{F04C3}"; font.pixelSize: 16; color: Theme.accent }
                Lb { anchors { left: dIcon.right; leftMargin: 10; right: dBtn.left; rightMargin: 8; verticalCenter: parent.verticalCenter } elide: Text.ElideRight; px: 10; text: `playing on ${root.sp.device ?? ""}` }
                MusicPill {
                    id: dBtn
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    text: root.showDevices ? "close" : "devices"
                    onClicked: { root.showDevices = !root.showDevices; if (root.showDevices) root.devicesWanted(); }
                }
            }
            Flow {
                visible: root.spot && root.showDevices
                width: parent.width
                spacing: 8
                Repeater {
                    model: root.devices
                    MusicPill {
                        required property var modelData
                        text: modelData.name
                        main: modelData.active
                        onClicked: { root.spTransfer(modelData.id); root.showDevices = false; }
                    }
                }
                Lb { visible: !root.devices.length; px: 10; text: "looking for your devices…" }
            }
        }
    }

    // Spotify: what plays next; a tap on one skips there
    Lb { id: nextUp; visible: root.spot && root.queue.length > 0; anchors { top: card.bottom; topMargin: 16 } x: 8; text: "next up" }
    Flickable {
        visible: nextUp.visible
        anchors { left: parent.left; right: parent.right; top: nextUp.bottom; topMargin: 8; bottom: parent.bottom }
        clip: true
        contentHeight: qCol.height
        boundsBehavior: Flickable.StopAtBounds
        Column {
            id: qCol
            width: parent.width
            spacing: 2
            Repeater {
                model: root.queue
                Rectangle {
                    required property var modelData
                    required property int index
                    width: qCol.width
                    height: 46
                    radius: Theme.corner(20)
                    color: qTap.pressed ? Theme.s3 : qHov.hovered ? Theme.s2 : "transparent"
                    TapHandler { id: qTap; onTapped: root.spDo("skip", String(index + 1)) }
                    HoverHandler { id: qHov; cursorShape: Qt.PointingHandCursor }
                    Art { id: qArt; x: 6; anchors.verticalCenter: parent.verticalCenter; width: 34; height: 34; step: 2; url: modelData.art }
                    Column {
                        anchors { left: qArt.right; leftMargin: 10; right: qLen.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                        Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: modelData.title; font { family: Theme.ui; pixelSize: 14 } color: Theme.fg }
                        Lb { width: parent.width; elide: Text.ElideRight; px: 9; text: modelData.artist }
                    }
                    Lb { id: qLen; anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter } px: 10; text: Media.time(modelData.dur) }
                }
            }
        }
    }
}
