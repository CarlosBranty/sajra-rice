import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Wayland
import qs
import qs.components
import qs.services

// музыка: Super+Alt+M или клик по мини-плееру в быстрых настройках. Узкая плавающая панель у правого края, выезжает справа:
// плеер mpv (~/.local/bin/musica, он же в MPRIS) и библиотека ~/Music по альбомам или папкам, с поиском. Экран не гасит;
// клик мимо панели или Esc — закрыть. Индекс — ~/.local/bin/musica-index → ~/.cache/musica/library.json, его
// пересобираем при каждом открытии (неизменённые файлы берутся из кэша, это доли секунды).
// Local | Server: сервер Qodi Music (~/.local/bin/musica-remote login URL USER) → ~/.cache/musica/remote.json,
// синхронизируется при каждом открытии; песни — URL потока, mpv играет их напрямую.
// Spotify: ~/.local/bin/musica-spotify (login with your own developer app, Premium) → ~/.cache/musica/spotify.json,
// re-synced on open when older than 10 minutes. Its "playlists" tab shows Liked Songs and your playlists (someone else's
// play as a whole: Spotify doesn't let personal apps read their songs). Songs are spotify: URIs, played on Soloist
// (Spotify's own headless Spotify Connect player, run as the user service musica-soloist) through musica-spotify play
// Two columns: left what plays (MusicNow: Spotify from musica-spotify now, polled while open, else the MPRIS player),
// right the library. Spotify adds a heart and play-next on its songs, a device picker, the queue, and search over all
// of Spotify above the library's own matches
// ⚙ в шапке — настройки (MusicSettings): папка библиотеки и вход на сервер, вместо поиска и списка
// Lists (the third tab): ~/.config/musica/playlists.json, { lists: [{ name, tracks: [path] }] }. A path is a file or a
// server URL, so one list mixes both libraries; a song no longer in either shows by its file name. + on a song or an
// album opens the picker (MusicPick); in a list, − takes a song out and the bin deletes the list
PanelWindow {
    id: root

    readonly property real w: 760 // ширина панели, px макета: two columns, what plays (MusicNow) and the library
    readonly property real leftW: 330
    readonly property string bin: Quickshell.env("HOME") + "/.local/bin/"

    property bool open: false
    function toggle() { open = !open; }
    function close() { open = false; }
    property bool settings: false
    onSettingsChanged: if (!settings) search.forceActiveFocus(); else panel.forceActiveFocus()
    onOpenChanged: if (open) {
        settings = false; adding = null; indexer.running = true; remoteSync.running = true; listsFile.reload(); search.forceActiveFocus();
        // the whole library is many requests and Spotify limits personal apps: not on every open
        // a failed sync (offline) tries again; a signed-out or expired one waits for ⚙
        if (spot.userId && spot.error !== "login_expired" && spot.error !== "not_logged_in" && Date.now() / 1000 - (spot.synced ?? 0) > 600) spotSync.running = true;
    }

    property real t: open ? 1 : 0
    Behavior on t { NumberAnimation { duration: Theme.t; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.glide } }

    visible: t > 0
    // на весь экран, но прозрачно: клик мимо панели — закрыть (как у быстрых настроек, только без затемнения)
    anchors { left: true; right: true; top: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None // сразу печатать в поиск
    WlrLayershell.namespace: "glyph-music"

    // --- библиотека: локальная или с сервера
    readonly property string cache: (Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache") + "/musica/"
    property string source: "local" // local | server | spotify
    property var localLib: []
    property string localRoot: ""   // какую папку проиндексировали
    property string musicDir: ""    // выбранная в настройках, "" — по умолчанию
    property var remote: ({ tracks: [] }) // server, user, error, tracks
    property var spot: ({ tracks: [], lists: [] }) // user, userId, synced, error, tracks, lists: [{ name, uri, art, tracks: [uri] | null }]
    readonly property var lib: source === "server" ? (remote.tracks ?? []) : source === "spotify" ? (spot.tracks ?? []) : localLib
    function isSpot(p) { return String(p).startsWith("spotify:"); }
    FileView {
        path: root.cache + "library.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: try { const d = JSON.parse(text()); root.localLib = d.tracks ?? []; root.localRoot = d.root ?? ""; } catch (e) {}
    }
    FileView {
        path: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/musica/music-dir"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.musicDir = text().split("\n")[0].trim()
    }
    FileView {
        path: root.cache + "remote.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: try { root.remote = JSON.parse(text()); } catch (e) {}
    }
    FileView {
        path: root.cache + "spotify.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: try { root.spot = JSON.parse(text()); } catch (e) {}
    }
    Process { id: indexer; command: [root.bin + "musica-index"] }
    Process { id: remoteSync; command: [root.bin + "musica-remote", "sync"] }
    Process { id: spotSync; command: [root.bin + "musica-spotify", "sync"] }
    // --- Spotify, live: what plays (musica-spotify now, every 1.5 s while the panel is open: Soloist here costs
    // ~0.1 s; on another device it goes through the Web API, so every 4 s), what plays next, the devices
    property var spNow: ({ src: "none" })
    property real spTick: Date.now()
    readonly property real spPos: !spNow.uri ? 0 : Math.min(spNow.dur || 0, spNow.pos + (spNow.playing ? Math.max(0, spTick - spNow.at) * (spNow.speed || 1) : 0))
    property var spQueue: []
    property var spDevices: []
    // Spotify on the card: when it plays, or nothing else plays and it has a song (mpv playing wins)
    readonly property bool spOn: !!spNow.uri && (spNow.playing || !(pl?.isPlaying ?? false)) && !(mine && pl?.isPlaying)
    readonly property var liked: {
        const m = {};
        const l = (spot.lists ?? []).find(x => String(x.uri).endsWith(":collection"));
        for (const u of l?.tracks ?? []) m[u] = true;
        return m;
    }
    Timer {
        running: root.open && !!root.spot.userId
        interval: root.spNow.src === "api" ? 4000 : 1500
        repeat: true
        triggeredOnStart: true
        onTriggered: if (!spNowProc.running) spNowProc.running = true
    }
    Timer { running: root.open && !!root.spNow.playing; interval: 250; repeat: true; onTriggered: root.spTick = Date.now() }
    Process {
        id: spNowProc
        command: [root.bin + "musica-spotify", "now"]
        stdout: StdioCollector {
            onStreamFinished: try { const d = JSON.parse(text); root.spTick = Date.now(); if (d.src === "soloist") d.at = Math.min(d.at, Date.now()); root.spNow = d; } catch (e) {}
        }
    }
    onSpNowChanged: if (spNow.uri !== spQueueFor && open) { spQueueFor = spNow.uri ?? ""; spQueueProc.running = true; }
    property string spQueueFor: ""
    Process {
        id: spQueueProc
        command: [root.bin + "musica-spotify", "queue"]
        stdout: StdioCollector { onStreamFinished: try { root.spQueue = JSON.parse(text); } catch (e) {} }
    }
    Process {
        id: spDevicesProc
        command: [root.bin + "musica-spotify", "devices"]
        stdout: StdioCollector { onStreamFinished: try { root.spDevices = JSON.parse(text); } catch (e) {} }
    }
    // a control, a heart, a device: one at a time in order; then what plays is read again (and the queue after a
    // change of song or a song queued)
    property var spPending: []
    function spRun(args) { spPending = spPending.concat([args]); if (!spCmd.running) spNext(); }
    function spNext() {
        if (!spPending.length) return;
        spCmd.command = [bin + "musica-spotify"].concat(spPending[0]);
        spPending = spPending.slice(1);
        spCmd.running = true;
    }
    Process {
        id: spCmd
        stderr: StdioCollector { id: spCmdErr }
        onExited: code => {
            if (code !== 0) { root.spotErr = spCmdErr.text.trim().split("\n").pop() || "Spotify didn't do it"; spotErrClear.restart(); }
            if (String(command[1]) === "do" && command[2] === "queue" || command[1] === "transfer") spQueueProc.running = true;
            if (!spNowProc.running) spNowProc.running = true;
            root.spNext();
        }
    }
    // --- Spotify search: all of Spotify, as you type (after a pause), above your own library's matches
    property var spFound: null
    Timer { id: spSearchWait; interval: 450; onTriggered: { spSearchProc.command = [root.bin + "musica-spotify", "search", root.spSearchKey]; spSearchProc.running = true; } }
    // what to search Spotify for: typing, switching to the Spotify tab or the account loading all start it
    readonly property string spSearchKey: source === "spotify" && spot.userId && q.trim().length >= 2 ? q.trim() : ""
    onSpSearchKeyChanged: { spFound = null; if (spSearchKey) spSearchWait.restart(); else spSearchWait.stop(); }
    Process {
        id: spSearchProc
        stdout: StdioCollector { onStreamFinished: try { root.spFound = JSON.parse(text); } catch (e) {} }
    }
    readonly property var spFoundGroups: {
        if (!spFound || source !== "spotify" || !q.trim()) return [];
        const g = [];
        // artists first: one plays as itself (its popular songs and on), like its page's play button
        for (const r of spFound.artists ?? []) g.push({ key: "found\n" + r.uri, name: r.name, sub: "artist", art: r.art, tracks: [], dur: 0, ctx: r.uri, whole: true });
        if (spFound.tracks?.length) g.push({ key: "found\nsongs", name: "Songs on Spotify", sub: "", art: spFound.tracks[0].art, tracks: spFound.tracks, dur: 0 });
        for (const a of spFound.albums ?? []) g.push({ key: "found\n" + a.uri, name: a.name, sub: `album · ${a.sub}`, art: a.art, tracks: [], dur: 0, ctx: a.uri, whole: true });
        for (const p of spFound.playlists ?? []) g.push({ key: "found\n" + p.uri, name: p.name, sub: `playlist · ${p.sub}`, art: p.art, tracks: [], dur: 0, ctx: p.uri, whole: true });
        return g;
    }

    // a play runs here, not detached, so what Spotify or its player refused shows under the tabs for a while
    property string spotErr: ""
    Timer { id: spotErrClear; interval: 9000; onTriggered: root.spotErr = "" }
    Process {
        id: spotPlay
        function go(args) {
            root.spotErr = "";
            command = [root.bin + "musica-spotify", "play"].concat(args);
            running = false;
            running = true;
        }
        stderr: StdioCollector { id: spotPlayErr }
        onExited: code => {
            if (code === 0) return;
            root.spotErr = spotPlayErr.text.trim().split("\n").pop() || "Spotify didn't play";
            spotErrClear.restart();
        }
    }
    readonly property string spotNote: {
        const e = spot.error;
        if (e === "not_logged_in" || (!spot.userId && !e)) return "not connected · ⚙ → spotify";
        if (e === "login_expired") return "session expired · ⚙ → spotify";
        if (e) return `spotify: ${e}`;
        return "";
    }
    readonly property string remoteNote: {
        const e = remote.error;
        if (e === "not_logged_in" || (!remote.server && !e)) return "not connected · musica-remote login URL USER";
        if (e === "login_expired") return "session expired · musica-remote login URL USER";
        if (e) return `server unreachable · ${e}`;
        return "";
    }

    // --- lists
    readonly property string conf: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/musica/"
    property var lists: []
    FileView {
        id: listsFile
        path: root.conf + "playlists.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: try { const d = JSON.parse(text()); root.lists = (d.lists ?? []).filter(l => l && typeof l.name === "string" && Array.isArray(l.tracks)); } catch (e) {}
    }
    // written through a temp file and mv, so a half-written file is never read back; the folder may not exist yet
    function saveLists(a) {
        lists = a;
        Quickshell.execDetached(["bash", "-c", 'mkdir -p "$1" && printf "%s\\n" "$2" > "$1/playlists.json.tmp" && mv -f "$1/playlists.json.tmp" "$1/playlists.json"',
            "bash", conf, JSON.stringify({ lists: a }, null, 2)]);
    }
    // every song some list holds, by path: its row shows a tick
    readonly property var listed: {
        const m = {};
        for (const l of lists) for (const p of l.tracks) m[p] = true;
        return m;
    }
    function copyLists() { return lists.map(l => ({ name: l.name, tracks: l.tracks.slice() })); }
    function addTo(i, paths) {
        const a = copyLists();
        for (const p of paths) if (!a[i].tracks.includes(p)) a[i].tracks.push(p);
        saveLists(a);
    }
    function newList(name, paths) {
        const at = lists.findIndex(l => l.name.toLowerCase() === name.toLowerCase());
        if (at >= 0) return addTo(at, paths); // the same name: into that one
        saveLists(copyLists().concat([{ name, tracks: Array.from(new Set(paths)) }]));
    }
    function dropFrom(i, k) { const a = copyLists(); a[i].tracks.splice(k, 1); saveLists(a); }
    function removeList(i) { const a = copyLists(); a.splice(i, 1); saveLists(a); }
    // what the picker is adding: { paths, what }, null while it is closed
    property var adding: null
    onAddingChanged: if (!adding && !settings) search.forceActiveFocus()

    // every song either library knows, by path: a list's tracks are looked up here
    readonly property var known: {
        const m = {};
        for (const t of localLib) m[t.path] = t;
        for (const t of remote.tracks ?? []) m[t.path] = t;
        for (const t of spot.tracks ?? []) m[t.path] = t;
        return m;
    }
    function stub(p) {
        const f = decodeURIComponent(String(p).split("?")[0].split("/").pop() || p);
        return { path: p, title: f.replace(/\.[^.]+$/, ""), artist: "", album: "", folder: "", dur: 0, track: 0, disc: 0 };
    }

    property string mode: "album" // album | artist | folder | list
    property string q: ""
    property var fold: ({})       // ключ группы → развёрнута ли (если трогали руками)

    function norm(s) { return String(s ?? "").toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, ""); }

    readonly property var groups: {
        if (mode === "list") return lists.map((l, i) => {
            const tracks = l.tracks.map(p => known[p] ?? stub(p));
            const art = tracks.find(t => t.art)?.art ?? "";
            return { key: "list\n" + l.name, name: l.name, sub: "", art, tracks, dur: tracks.reduce((s, t) => s + (t.dur || 0), 0), list: i };
        });
        // Spotify's third tab: Liked Songs and the playlists, each played as itself (its context)
        if (source === "spotify" && mode === "folder") return (spot.lists ?? []).map(l => {
            const tracks = (l.tracks ?? []).map(u => known[u]).filter(t => !!t);
            return { key: "spotify\n" + l.uri, name: l.name, sub: l.tracks ? "" : "followed playlist", art: l.art || (tracks.find(t => t.art)?.art ?? ""),
                     tracks, dur: tracks.reduce((s, t) => s + (t.dur || 0), 0), ctx: l.uri, whole: !l.tracks };
        });
        const m = new Map();
        // by artist: the album's artist (a song with guests stays with its album), one group whatever the accents or case
        if (mode === "artist") {
            for (const t of lib) {
                const who = t.albumArtist || t.artist || "unknown artist";
                const key = "@" + norm(who);
                let g = m.get(key);
                if (!g) { g = { key, name: who, sub: "", art: t.art, tracks: [], dur: 0, albums: new Set() }; m.set(key, g); }
                g.tracks.push(t);
                g.dur += t.dur || 0;
                g.albums.add(t.album || t.folder);
                if (!g.art && t.art) g.art = t.art;
            }
            const out = Array.from(m.values());
            for (const g of out) {
                g.sub = g.albums.size === 1 ? "1 album" : `${g.albums.size} albums`;
                delete g.albums;
                g.tracks.sort((a, b) => (a.album || a.folder).localeCompare(b.album || b.folder) || (a.disc - b.disc) || (a.track - b.track) || a.path.localeCompare(b.path));
            }
            out.sort((a, b) => a.name.localeCompare(b.name));
            return out;
        }
        for (const t of lib) {
            const byAlbum = mode === "album" && !!t.album;
            const key = byAlbum ? `${t.albumArtist || t.artist}\n${t.album}` : `/${t.folder}`;
            let g = m.get(key);
            if (!g) {
                const parts = t.folder ? t.folder.split("/") : [];
                g = { key, name: byAlbum ? t.album : (parts.pop() || "music"), sub: byAlbum ? (t.albumArtist || t.artist) : parts.join(" / "), art: t.art, tracks: [], dur: 0,
                      ctx: byAlbum ? (t.albumUri ?? "") : "" }; // Spotify: the album plays as itself, on from the song
                m.set(key, g);
            }
            g.tracks.push(t);
            g.dur += t.dur || 0;
            if (!g.art && t.art) g.art = t.art;
        }
        const out = Array.from(m.values());
        for (const g of out)
            g.tracks.sort((a, b) => (a.disc - b.disc) || (a.track - b.track) || a.path.localeCompare(b.path));
        out.sort((a, b) => a.sub.localeCompare(b.sub) || a.name.localeCompare(b.name));
        return out;
    }
    // поиск: все слова, без регистра и ударений, по треку, исполнителю, альбому и папке
    readonly property var shown: {
        const words = norm(q).split(/\s+/).filter(w => w);
        if (!words.length) return groups.map(g => ({ g, hits: g.tracks }));
        const out = spFoundGroups.map(g => ({ g, hits: g.tracks }));
        for (const g of groups) {
            const head = norm(`${g.name} ${g.sub}`);
            const hits = g.tracks.filter(t => {
                const s = `${head} ${norm(`${t.title} ${t.artist} ${t.album ?? ""} ${t.folder}`)}`; // album too: in a list the head is the list's name
                return words.every(w => s.includes(w));
            });
            if (hits.length) out.push({ g, hits });
        }
        return out;
    }
    readonly property int count: shown.reduce((s, x) => s + x.hits.length, 0)
    // searching Spotify too: say what came from all of Spotify, not only how many songs matched
    readonly property string foundLabel: {
        if (spSearchKey && !spFound) return "searching spotify…";
        return spFoundGroups.length ? `${count + spFoundGroups.filter(g => g.whole).length} found on spotify` : `${count} found`;
    }

    function opened(g) {
        if (q) return true;
        if (fold[g.key] !== undefined) return fold[g.key];
        return groups.length <= 3 || g.tracks.some(t => t.path === now);
    }
    function flip(g) { const f = Object.assign({}, fold); f[g.key] = !opened(g); fold = f; }

    // песни группы по порядку, с i-й — mpv перезапускается (musica lista), MPRIS-плеер приходит заново
    // Spotify songs go to Soloist (musica-spotify play) always inside a context, the only way a Connect player takes them:
    // an album or playlist from the i-th song; a loose one (an artist, a list of ours) inside its own album.
    // A list of ours mixing both plays its files only
    function play(g, i) {
        const at = g.tracks[i]?.path ?? "";
        if (g.ctx && (isSpot(at) || g.whole))
            return spotPlay.go(["--context", g.ctx].concat(isSpot(at) ? ["--offset", at] : []));
        const files = g.tracks.filter(t => !isSpot(t.path));
        if (!files.length)
            return g.tracks[i]?.albumUri ? spotPlay.go(["--context", g.tracks[i].albumUri, "--offset", at]) : spotPlay.go([at]);
        const from = Math.max(0, files.findIndex(t => t.path === at));
        Quickshell.execDetached(["env", "MUSICA_QUIET=1", bin + "musica", "lista", String(from)].concat(files.map(t => t.path)));
    }
    function shuffleAll() {
        if (source === "local") return Quickshell.execDetached(["env", "MUSICA_QUIET=1", bin + "musica", "aleatorio"]);
        if (source === "spotify")
            return spot.userId && spotPlay.go(["--shuffle", "--context", `spotify:user:${spot.userId}:collection`]);
        const a = lib.map(t => t.path);
        for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; }
        if (a.length) Quickshell.execDetached(["env", "MUSICA_QUIET=1", bin + "musica", "lista", "0"].concat(a));
    }

    // --- плеер: свой mpv, иначе любой играющий
    readonly property MprisPlayer pl: Media.players.find(p => p.identity === "mpv") ?? Media.player
    readonly property bool mine: pl?.identity === "mpv"
    readonly property string now: {
        if (spOn) return spNow.uri ?? "";
        const u = mine ? String(pl.metadata?.["xesam:url"] ?? "") : "";
        if (u.startsWith("file://")) return decodeURIComponent(u.slice(7));
        return /^https?:\/\//.test(u) ? u.split("?")[0] : ""; // поток с сервера: path в remote.json без токена
    }
    property real pos: 0
    Timer {
        running: root.open && !!root.pl
        interval: 500
        repeat: true
        triggeredOnStart: true
        onTriggered: root.pos = root.pl?.position ?? 0
    }
    onNowChanged: pos = pl?.position ?? 0

    MouseArea { anchors.fill: parent; enabled: root.open; onPressed: root.close() }

    Stage {
        Rectangle {
            id: panel
            anchors { right: parent.right; rightMargin: 14 - 24 * (1 - root.t); top: parent.top; topMargin: 14 + (Theme.state.barAt === "top" ? Theme.barOff : 0); bottom: parent.bottom; bottomMargin: 14 }
            width: root.w
            opacity: root.t
            radius: Theme.corner(36)
            color: Theme.s1
            border { width: 1; color: Theme.s2 }
            focus: true
            Keys.onEscapePressed: root.adding ? root.adding = null : root.settings ? root.settings = false : root.close() // из настроек — назад к списку
            MouseArea { anchors.fill: parent; onClicked: if (!root.settings && !root.adding) search.forceActiveFocus() }

            // what plays, big: left column
            MusicNow {
                id: nowCol
                x: 18
                width: root.leftW
                anchors { top: parent.top; topMargin: 18; bottom: parent.bottom; bottomMargin: 14 }
                pl: root.pl
                plPos: root.pos
                spot: root.spOn
                sp: root.spNow
                spPos: root.spPos
                queue: root.spQueue
                devices: root.spDevices
                liked: root.liked
                onSpDo: (action, arg) => root.spRun(["do", action].concat(arg ? [arg] : []))
                onSpLike: (uri, on) => root.spRun([on ? "like" : "unlike", uri])
                onSpTransfer: id => root.spRun(["transfer", id])
                onDevicesWanted: spDevicesProc.running = true
            }

            Column {
                id: head
                x: root.leftW + 40
                y: 18
                width: parent.width - x - 18
                spacing: 14

                // шапка: заголовок, всё вперемешку, закрыть
                Item {
                    width: parent.width
                    height: 40
                    Column {
                        x: 6
                        anchors.verticalCenter: parent.verticalCenter
                        Text { text: "Music"; font { family: Theme.ui; pixelSize: 20; weight: Font.DemiBold } color: Theme.fg }
                        Lb { px: 10; text: root.settings ? "settings" : root.q ? root.foundLabel : root.mode === "list" ? `${root.lists.length} ${root.lists.length === 1 ? "list" : "lists"}` : `${root.lib.length} songs · ${root.groups.length} ${root.mode === "album" ? "albums" : root.mode === "artist" ? "artists" : root.source === "spotify" ? "playlists" : "folders"}` }
                    }
                    Row {
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        spacing: 10
                        MusicBtn { icon: "\u{F049D}"; onClicked: root.shuffleAll() }
                        MusicBtn { icon: "\u{F0493}"; on: root.settings; onClicked: root.settings = !root.settings }
                        MusicBtn { icon: "\u{F0156}"; onClicked: root.close() }
                    }
                }

                // поиск
                Rectangle {
                    visible: !root.settings
                    width: parent.width
                    height: 48
                    radius: Theme.corner(24)
                    color: Theme.s2
                    Icon { id: lens; x: 16; anchors.verticalCenter: parent.verticalCenter; text: "\u{F0349}"; color: Theme.grey; font.pixelSize: 19 }
                    TextInput {
                        id: search
                        anchors { left: lens.right; leftMargin: 12; right: clear.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                        font { family: Theme.ui; pixelSize: 16 }
                        color: Theme.fg
                        selectionColor: Theme.s3
                        clip: true
                        onTextChanged: root.q = text
                        cursorDelegate: Rectangle {
                            width: 2
                            color: Theme.accent
                            Timer { running: search.activeFocus; interval: 500; repeat: true; onTriggered: parent.opacity = 1 - parent.opacity }
                        }
                        Text { visible: !search.text; x: 4; text: "Search songs, artists, albums"; font: search.font; color: Theme.mute }
                        Keys.onPressed: e => {
                            if (e.key === Qt.Key_Escape) {
                                if (search.text) search.text = ""; else root.close();
                                e.accepted = true;
                            } else if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && root.shown.length) {
                                // Enter — первая найденная песня, дальше её альбом/папка по порядку
                                const x = root.shown[0];
                                root.play(x.g, Math.max(0, x.g.tracks.findIndex(t => t.path === x.hits[0].path)));
                                e.accepted = true;
                            } else if (e.key === Qt.Key_Tab) {
                                root.mode = ({ album: "artist", artist: "folder", folder: "list", list: "album" })[root.mode];
                                e.accepted = true;
                            }
                        }
                    }
                    Icon {
                        id: clear
                        anchors { right: parent.right; rightMargin: 16; verticalCenter: parent.verticalCenter }
                        visible: !!search.text
                        text: "\u{F0156}"
                        font.pixelSize: 17
                        color: Theme.grey
                        TapHandler { onTapped: search.text = "" }
                    }
                }

                // своя библиотека или сервер Qodi Music; a list mixes both, so not over the lists
                MusicTabs {
                    visible: !root.settings && root.mode !== "list"
                    width: parent.width
                    opts: [["local", "local"], ["server", "server"], ["spotify", "spotify"]]
                    value: root.source
                    onPicked: v => { root.source = v; root.fold = {}; }
                }

                // по альбомам / по папкам (Tab в поиске)
                MusicTabs {
                    visible: !root.settings
                    width: parent.width
                    opts: [["album", "albums"], ["artist", "artists"], ["folder", root.source === "spotify" ? "playlists" : "folders"], ["list", "lists"]]
                    value: root.mode
                    onPicked: v => root.mode = v
                }

                Lb {
                    visible: !!root.spotErr && !root.settings
                    x: 6
                    width: parent.width - 12
                    wrapMode: Text.Wrap
                    px: 10
                    color: Theme.accent
                    text: root.spotErr
                }
            }

            // библиотека
            Flickable {
                id: list
                visible: !root.settings
                // off while the picker is open: its rows' handlers would still see a click on the card above them (a
                // MouseArea there doesn't stop pointer handlers) and play the song under it
                enabled: !root.adding
                anchors { left: head.left; leftMargin: -6; right: parent.right; rightMargin: 12; top: head.bottom; topMargin: 12; bottom: parent.bottom; bottomMargin: 14 }
                clip: true
                contentHeight: groupsCol.height
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: groupsCol
                    width: list.width
                    spacing: 4
                    Repeater {
                        model: root.shown
                        MusicGroup {
                            required property var modelData
                            width: groupsCol.width
                            g: modelData.g
                            hits: modelData.hits
                            now: root.now
                            listed: root.listed
                            liked: root.liked
                            onQueued: path => root.spRun(["do", "queue", path])
                            onHearted: (path, on) => root.spRun([on ? "like" : "unlike", path])
                            open: root.opened(modelData.g)
                            onToggled: root.flip(modelData.g)
                            onPicked: i => root.play(modelData.g, i)
                            onAdd: (paths, what) => { root.adding = { paths, what }; pick.focusField(); }
                            onDrop: i => root.dropFrom(modelData.g.list, i)
                            onRemove: root.removeList(modelData.g.list)
                        }
                    }
                    Lb {
                        visible: root.shown.length === 0
                        width: groupsCol.width
                        topPadding: 30
                        horizontalAlignment: Text.AlignHCenter
                        text: root.mode === "list" && !root.lists.length ? "no lists yet · + on a song or an album"
                            : root.source === "server" && root.remoteNote && root.mode !== "list" ? root.remoteNote
                            : root.source === "spotify" && root.spotNote && root.mode !== "list" ? root.spotNote
                            : root.lib.length ? "nothing found"
                            : root.source === "server" ? "no music on the server" : root.source === "spotify" ? "nothing saved on Spotify yet" : "no music in ~/Music"
                    }
                }
            }

            // the picker: over the list, at the bottom; a tap on the dimmed list closes it
            Rectangle {
                anchors { fill: list }
                visible: !!root.adding
                radius: Theme.corner(24)
                color: Theme.fade(Theme.s1, 0.7)
                MouseArea { anchors.fill: parent; onClicked: root.adding = null }
            }
            MusicPick {
                id: pick
                visible: !!root.adding
                anchors { left: head.left; leftMargin: -6; right: parent.right; rightMargin: 12; bottom: parent.bottom; bottomMargin: 14 }
                what: root.adding?.what ?? ""
                paths: root.adding?.paths ?? []
                lists: root.lists
                onPicked: i => { root.addTo(i, paths); root.adding = null; }
                onCreated: name => { root.newList(name, paths); root.adding = null; }
                onDismissed: root.adding = null
            }

            // настройки: вместо поиска и списка, своя прокрутка (форма входа длиннее, чем помещается)
            Flickable {
                id: prefs
                visible: root.settings
                anchors { left: head.left; right: parent.right; rightMargin: 18; top: head.bottom; topMargin: 4; bottom: parent.bottom; bottomMargin: 14 }
                clip: true
                contentHeight: form.height
                boundsBehavior: Flickable.StopAtBounds
                MusicSettings {
                    id: form
                    width: prefs.width
                    bin: root.bin
                    dir: root.musicDir
                    indexed: root.localRoot
                    localCount: root.localLib.length
                    remote: root.remote
                    remoteNote: root.remoteNote
                    spot: root.spot
                    spotNote: root.spotNote
                    onDirSaved: indexer.running = true
                }
            }
        }
    }
}
