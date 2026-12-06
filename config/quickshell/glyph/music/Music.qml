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
// Laid out like Spotify: search on top, the library down the left (MusicLibRow), in the middle what is open (an album,
// artist, playlist or list with its songs, MusicTrack), the search results or the queue, and along the bottom what plays
// (MusicBar: Spotify from musica-spotify now, polled while open, else the MPRIS player). Spotify adds a heart and
// play-next on its songs, a device picker, the queue, and search over all of Spotify above the library's own matches
// ⚙ в шапке — настройки (MusicSettings): папка библиотеки и вход на сервер, вместо открытого в середине
// Lists (the third tab): ~/.config/musica/playlists.json, { lists: [{ name, tracks: [path] }] }. A path is a file or a
// server URL, so one list mixes both libraries; a song no longer in either shows by its file name. + on a song or an
// album opens the picker (MusicPick); in a list, − takes a song out and the bin deletes the list
PanelWindow {
    id: root

    readonly property real w: 760 // ширина панели, px макета
    readonly property real sideW: 220 // the library column
    readonly property string bin: Quickshell.env("HOME") + "/.local/bin/"

    property bool open: false
    function toggle() { open = !open; }
    function close() { open = false; }
    property bool settings: false
    onSettingsChanged: if (!settings) search.forceActiveFocus(); else panel.forceActiveFocus()
    onOpenChanged: if (open) {
        settings = false; adding = null; queueOpen = false; indexer.running = true; remoteSync.running = true; listsFile.reload(); search.forceActiveFocus();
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
    onQChanged: if (q) queueOpen = false
    property bool queueOpen: false // the queue in the middle, from the playing bar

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

    // what is open in the middle: the one picked in the library column, else (nothing picked yet, or gone after a
    // change of source or tab) the first
    property string selKey: ""
    readonly property var sel: groups.find(g => g.key === selKey) ?? groups[0] ?? null
    function openGroup(g) { selKey = g.key; queueOpen = false; settings = false; search.text = ""; }
    property bool sure: false     // a list's bin was tapped once
    onSureChanged: if (sure) unsure.restart()
    onSelChanged: sure = false
    Timer { id: unsure; interval: 2500; onTriggered: root.sure = false }

    // what a group is, by its key (see groups): a word for its label
    function kindOf(g) {
        const k = g.key;
        if (k.startsWith("list\n")) return "list";
        if (k.startsWith("spotify\n")) return "playlist";
        if (k.startsWith("@")) return "artist";
        if (k.startsWith("/")) return "folder";
        if (k.startsWith("found\n")) return g.sub.split(" · ")[0] || "songs";
        return "album";
    }
    function songs(n) { return `${n} ${n === 1 ? "song" : "songs"}`; }
    // its line in the library column
    function lineOf(g) {
        const k = kindOf(g);
        if (k === "playlist") return g.whole ? "followed playlist" : `playlist · ${songs(g.tracks.length)}`;
        if (k === "list") return `list · ${songs(g.tracks.length)}`;
        if (k === "folder") return g.sub ? `folder · ${g.sub}` : "folder";
        return g.sub ? `${k} · ${g.sub}` : k;
    }
    // its line under the name when open
    function aboutOf(g) {
        const a = [];
        if (g.sub && !g.key.startsWith("found\n")) a.push(g.sub);
        if (g.whole) a.push("plays as a whole");
        else a.push(songs(g.tracks.length));
        if (g.dur >= 60) a.push(`${Math.round(g.dur / 60)} min`);
        return a.join(" · ");
    }
    // the group of what plays: its name in the accent (a playlist that plays as a whole, by its context)
    function isLive(g) { return g.tracks.some(t => t.path === now) || (spOn && !!g.ctx && g.ctx === spNow.ctx); }
    function fileUrl(p) {
        if (!p) return "";
        return /^https?:\/\//.test(p) ? p : "file://" + p.split("/").map(encodeURIComponent).join("/");
    }

    // search, laid out: Spotify's own results by kind, then the library's matches
    readonly property var foundSongs: spFoundGroups.find(g => g.key === "found\nsongs") ?? null
    readonly property var foundArtists: spFoundGroups.filter(g => g.whole && g.sub === "artist")
    readonly property var foundAlbums: spFoundGroups.filter(g => g.whole && g.sub.startsWith("album"))
    readonly property var foundLists: spFoundGroups.filter(g => g.whole && g.sub.startsWith("playlist"))
    // the first artist, else the first song's album
    readonly property var topResult: {
        if (foundArtists.length) return foundArtists[0];
        const t = foundSongs?.tracks[0];
        if (t?.albumUri) return { key: "found\n" + t.albumUri, name: t.album, sub: `album · ${t.albumArtist || t.artist}`, art: t.art, tracks: [], dur: 0, ctx: t.albumUri, whole: true };
        return foundAlbums[0] ?? null;
    }
    readonly property var libShown: shown.filter(x => !x.g.key.startsWith("found\n"))
    readonly property string emptyNote: root.mode === "list" && !root.lists.length ? "no lists yet · + on a song or an album"
        : root.source === "server" && root.remoteNote && root.mode !== "list" ? root.remoteNote
        : root.source === "spotify" && root.spotNote && root.mode !== "list" ? root.spotNote
        : root.lib.length ? "nothing found"
        : root.source === "server" ? "no music on the server" : root.source === "spotify" ? "nothing saved on Spotify yet" : "no music in ~/Music"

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
            // the picker, then the settings, the queue, the search, and only then the panel
            Keys.onEscapePressed: root.adding ? root.adding = null : root.settings ? root.settings = false : root.queueOpen ? root.queueOpen = false : root.q ? search.text = "" : root.close()
            MouseArea { anchors.fill: parent; onClicked: if (!root.settings && !root.adding) search.forceActiveFocus() }

            Column {
                id: head
                x: 18
                y: 18
                width: parent.width - 36
                spacing: 12

                // шапка: заголовок, поиск, всё вперемешку, настройки, закрыть
                Item {
                    width: parent.width
                    height: 46
                    Text { id: title; x: 6; anchors.verticalCenter: parent.verticalCenter; text: "Music"; font { family: Theme.ui; pixelSize: 20; weight: Font.DemiBold } color: Theme.fg }
                    Rectangle {
                        anchors { left: title.right; leftMargin: 18; right: btns.left; rightMargin: 14; verticalCenter: parent.verticalCenter }
                        height: 46
                        radius: Theme.corner(23)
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
                            Text { visible: !search.text; x: 4; text: root.source === "spotify" ? "Search Spotify and your library" : "Search songs, artists, albums"; font: search.font; color: Theme.mute }
                            Keys.onPressed: e => {
                                if (e.key === Qt.Key_Escape) {
                                    if (root.queueOpen) root.queueOpen = false; else if (search.text) search.text = ""; else root.close();
                                    e.accepted = true;
                                } else if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && root.shown.length) {
                                    // Enter — первая найденная песня, дальше её альбом/папка по порядку
                                    const x = root.shown[0];
                                    root.play(x.g, Math.max(0, x.g.tracks.findIndex(t => t.path === x.hits[0]?.path)));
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
                    Row {
                        id: btns
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        spacing: 10
                        MusicBtn { icon: "\u{F049D}"; onClicked: root.shuffleAll() }
                        MusicBtn { icon: "\u{F0493}"; on: root.settings; onClicked: root.settings = !root.settings }
                        MusicBtn { icon: "\u{F0156}"; onClicked: root.close() }
                    }
                }

                // своя библиотека, сервер Qodi Music или Spotify; how many on the right
                Item {
                    width: parent.width
                    height: 36
                    MusicTabs {
                        id: sources
                        width: 300
                        height: 36
                        opts: [["local", "local"], ["server", "server"], ["spotify", "spotify"]]
                        value: root.source
                        onPicked: v => root.source = v
                    }
                    Lb {
                        anchors { left: sources.right; leftMargin: 16; right: parent.right; rightMargin: 6; verticalCenter: parent.verticalCenter }
                        horizontalAlignment: Text.AlignRight
                        elide: Text.ElideLeft
                        px: 10
                        text: root.settings ? "settings" : root.q ? root.foundLabel : root.mode === "list" ? `${root.lists.length} ${root.lists.length === 1 ? "list" : "lists"}` : `${root.lib.length} songs · ${root.groups.length} ${root.mode === "album" ? "albums" : root.mode === "artist" ? "artists" : root.source === "spotify" ? "playlists" : "folders"}`
                    }
                }

                Lb {
                    visible: !!root.spotErr
                    x: 6
                    width: parent.width - 12
                    wrapMode: Text.Wrap
                    px: 10
                    color: Theme.accent
                    text: root.spotErr
                }
            }

            // --- the library column: tabs as pills, then every album, artist, playlist or list
            Rectangle {
                id: side
                x: 14
                width: root.sideW
                anchors { top: head.bottom; topMargin: 14; bottom: bar.top; bottomMargin: 12 }
                radius: Theme.corner(26)
                color: Theme.s2

                Lb { id: libLabel; x: 16; y: 16; px: 10; text: "your library" }
                Flow {
                    id: modes
                    anchors { left: parent.left; leftMargin: 12; right: parent.right; rightMargin: 12; top: libLabel.bottom; topMargin: 10 }
                    spacing: 6
                    Repeater {
                        // Tab in the search goes round them too
                        model: [["album", "albums"], ["artist", "artists"], ["folder", root.source === "spotify" ? "playlists" : "folders"], ["list", "lists"]]
                        Rectangle {
                            id: chip
                            required property var modelData
                            readonly property bool on: root.mode === modelData[0]
                            width: chipLb.implicitWidth + 22
                            height: 28
                            radius: 14
                            color: on ? Theme.fg : chipHov.hovered ? Theme.s3 : Theme.s1
                            Lb { id: chipLb; anchors.centerIn: parent; px: 9; text: chip.modelData[1]; color: chip.on ? Theme.ink : Theme.grey }
                            TapHandler { onTapped: root.mode = chip.modelData[0] }
                            HoverHandler { id: chipHov; cursorShape: Qt.PointingHandCursor }
                        }
                    }
                }
                Flickable {
                    id: libList
                    anchors { left: parent.left; leftMargin: 6; right: parent.right; rightMargin: 6; top: modes.bottom; topMargin: 10; bottom: parent.bottom; bottomMargin: 6 }
                    enabled: !root.adding
                    clip: true
                    contentHeight: libCol.height
                    boundsBehavior: Flickable.StopAtBounds
                    Column {
                        id: libCol
                        width: libList.width
                        spacing: 2
                        Repeater {
                            model: root.groups
                            MusicLibRow {
                                required property var modelData
                                width: libCol.width
                                g: modelData
                                sub: root.lineOf(modelData)
                                selected: !root.q && !root.queueOpen && !root.settings && root.sel?.key === modelData.key
                                live: root.isLive(modelData)
                                onPicked: root.openGroup(modelData)
                            }
                        }
                        Lb {
                            visible: root.groups.length === 0
                            x: 10
                            width: libCol.width - 20
                            topPadding: 16
                            wrapMode: Text.Wrap
                            px: 9
                            text: root.emptyNote
                        }
                    }
                }
            }

            // --- the middle: what is open, the search results, the queue or the settings
            Item {
                id: main
                anchors { left: side.right; leftMargin: 10; right: parent.right; rightMargin: 12; top: head.bottom; topMargin: 14; bottom: bar.top; bottomMargin: 12 }

                // an album, artist, playlist or list: big cover and play, then its songs
                Flickable {
                    id: detail
                    anchors.fill: parent
                    visible: !root.settings && !root.queueOpen && !root.q
                    enabled: !root.adding // a click through the picker would play the song under it
                    clip: true
                    contentHeight: dCol.height + 12
                    boundsBehavior: Flickable.StopAtBounds
                    readonly property string forKey: root.sel?.key ?? ""
                    onForKeyChanged: contentY = 0

                    Column {
                        id: dCol
                        width: detail.width
                        spacing: 2
                        visible: !!root.sel

                        Item {
                            width: parent.width
                            height: 164
                            Art { id: big; x: 8; y: 6; width: 140; height: 140; step: 4; url: root.fileUrl(root.sel?.art ?? "") }
                            Column {
                                anchors { left: big.right; leftMargin: 20; right: parent.right; rightMargin: 8; verticalCenter: big.verticalCenter }
                                spacing: 6
                                Lb { px: 10; text: root.sel ? root.kindOf(root.sel) : "" }
                                Text {
                                    width: parent.width
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: root.sel?.name ?? ""
                                    font { family: Theme.ui; pixelSize: 26; weight: Font.DemiBold }
                                    color: root.sel && root.isLive(root.sel) ? Theme.accent : Theme.fg
                                }
                                Lb { width: parent.width; elide: Text.ElideRight; px: 10; text: root.sel ? root.aboutOf(root.sel) : "" }
                                Item { width: 1; height: 4 }
                                Row {
                                    spacing: 12
                                    Rectangle {
                                        width: 48
                                        height: 48
                                        radius: 24
                                        color: Theme.accent
                                        opacity: root.sel && (root.sel.whole || root.sel.tracks.length) ? 1 : 0.4
                                        Icon { anchors.centerIn: parent; text: "\u{F040A}"; font.pixelSize: 24; color: Theme.on(Theme.accent) }
                                        TapHandler { enabled: !!root.sel && (root.sel.whole || root.sel.tracks.length > 0); onTapped: root.play(root.sel, 0) }
                                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                                    }
                                    // + the whole group to a list
                                    MusicBtn {
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: !!root.sel && root.sel.list === undefined && !root.sel.whole
                                        icon: "\u{F0415}"
                                        onClicked: { root.adding = { paths: root.sel.tracks.map(t => t.path), what: root.sel.name }; pick.focusField(); }
                                    }
                                    // a list's bin: red on the first tap, the second deletes it
                                    Rectangle {
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: root.sel?.list !== undefined
                                        width: 40
                                        height: 40
                                        radius: 20
                                        color: root.sure ? Theme.red : binTap.pressed ? Theme.fg : Theme.s2
                                        Icon { anchors.centerIn: parent; text: "\u{F09E7}"; font.pixelSize: 18; color: root.sure ? Theme.bg : binTap.pressed ? Theme.ink : Theme.fg }
                                        TapHandler {
                                            id: binTap
                                            onTapped: if (root.sure) { root.sure = false; root.removeList(root.sel.list); } else root.sure = true
                                        }
                                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                                    }
                                    Lb { anchors.verticalCenter: parent.verticalCenter; visible: root.sure; px: 9; color: Theme.red; text: "tap again to delete" }
                                }
                            }
                        }

                        // the songs' header
                        Item {
                            visible: !!root.sel && !root.sel.whole && root.sel.tracks.length > 0
                            width: parent.width
                            height: 30
                            Lb { x: 18; anchors.verticalCenter: parent.verticalCenter; px: 9; text: "#" }
                            Lb { x: 56; anchors.verticalCenter: parent.verticalCenter; px: 9; text: "title" }
                            Icon { anchors { right: parent.right; rightMargin: 20; verticalCenter: parent.verticalCenter } text: "\u{F0954}"; font.pixelSize: 14; color: Theme.grey }
                            Rectangle { anchors { left: parent.left; leftMargin: 8; right: parent.right; rightMargin: 8; bottom: parent.bottom } height: 1; color: Theme.s3 }
                        }
                        Item { width: 1; height: 4 }

                        Repeater {
                            model: root.sel && !root.sel.whole ? root.sel.tracks : []
                            MusicTrack {
                                required property var modelData
                                required property int index
                                width: dCol.width
                                t: modelData
                                g: root.sel
                                // an album by its track numbers; a list, playlist or artist by its order
                                no: root.kindOf(root.sel) === "album" && modelData.track ? String(modelData.track).padStart(2, "0") : String(index + 1).padStart(2, "0")
                                now: root.now
                                playing: root.spOn ? !!root.spNow.playing : (root.pl?.isPlaying ?? false)
                                listed: root.listed
                                liked: root.liked
                                onPicked: i => root.play(root.sel, i)
                                onAdd: (paths, what) => { root.adding = { paths, what }; pick.focusField(); }
                                onDrop: i => root.dropFrom(root.sel.list, i)
                                onQueued: path => root.spRun(["do", "queue", path])
                                onHearted: (path, on) => root.spRun([on ? "like" : "unlike", path])
                            }
                        }
                        Lb {
                            visible: !!root.sel && !!root.sel.whole
                            x: 18
                            width: parent.width - 36
                            topPadding: 8
                            wrapMode: Text.Wrap
                            px: 9
                            text: "Spotify doesn't let personal apps read the songs of playlists you only follow: ▶ plays it as a whole"
                        }
                    }
                    Lb {
                        visible: !root.sel
                        width: detail.width
                        topPadding: 40
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.Wrap
                        text: root.emptyNote
                    }
                }

                // search: Spotify's results (top result, songs, artists, albums, playlists), then your library's matches
                Flickable {
                    id: found
                    anchors.fill: parent
                    visible: !root.settings && !root.queueOpen && !!root.q
                    enabled: !root.adding
                    clip: true
                    contentHeight: fCol.height + 12
                    boundsBehavior: Flickable.StopAtBounds
                    readonly property string forQ: root.q
                    onForQChanged: contentY = 0

                    Column {
                        id: fCol
                        width: found.width
                        spacing: 6

                        Lb { visible: !!root.spSearchKey && !root.spFound; x: 8; topPadding: 8; px: 10; text: "searching spotify…" }

                        Lb { visible: !!root.topResult; x: 8; topPadding: 4; px: 10; text: "top result" }
                        Rectangle {
                            visible: !!root.topResult
                            width: parent.width
                            height: 112
                            radius: Theme.corner(26)
                            color: topTap.pressed ? Theme.s3 : Theme.s2
                            Art { id: topArt; x: 14; anchors.verticalCenter: parent.verticalCenter; width: 84; height: 84; step: 3; url: root.topResult?.art ?? "" }
                            Column {
                                anchors { left: topArt.right; leftMargin: 16; right: topPlay.left; rightMargin: 12; verticalCenter: parent.verticalCenter }
                                spacing: 4
                                Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: root.topResult?.name ?? ""; font { family: Theme.ui; pixelSize: 22; weight: Font.DemiBold } color: Theme.fg }
                                Lb { width: parent.width; elide: Text.ElideRight; px: 9; text: root.topResult?.sub ?? "" }
                            }
                            Rectangle {
                                id: topPlay
                                anchors { right: parent.right; rightMargin: 18; verticalCenter: parent.verticalCenter }
                                width: 48
                                height: 48
                                radius: 24
                                color: Theme.accent
                                Icon { anchors.centerIn: parent; text: "\u{F040A}"; font.pixelSize: 24; color: Theme.on(Theme.accent) }
                            }
                            TapHandler { id: topTap; onTapped: root.play(root.topResult, 0) }
                            HoverHandler { cursorShape: Qt.PointingHandCursor }
                        }

                        Lb { visible: !!root.foundSongs; x: 8; topPadding: 8; px: 10; text: "songs" }
                        Repeater {
                            model: root.foundSongs ? root.foundSongs.tracks.slice(0, 5) : []
                            MusicTrack {
                                required property var modelData
                                required property int index
                                width: fCol.width
                                t: modelData
                                g: root.foundSongs
                                no: String(index + 1).padStart(2, "0")
                                now: root.now
                                playing: root.spOn ? !!root.spNow.playing : (root.pl?.isPlaying ?? false)
                                listed: root.listed
                                liked: root.liked
                                onPicked: i => root.play(root.foundSongs, i)
                                onAdd: (paths, what) => { root.adding = { paths, what }; pick.focusField(); }
                                onQueued: path => root.spRun(["do", "queue", path])
                                onHearted: (path, on) => root.spRun([on ? "like" : "unlike", path])
                            }
                        }

                        // artists, albums, playlists: a row of cards each, scrolled sideways
                        Repeater {
                            model: [["artists", root.foundArtists], ["albums", root.foundAlbums], ["playlists", root.foundLists]]
                            Column {
                                id: shelf
                                required property var modelData
                                visible: modelData[1].length > 0
                                width: fCol.width
                                spacing: 2
                                Lb { x: 8; topPadding: 8; px: 10; text: shelf.modelData[0] }
                                Flickable {
                                    width: parent.width
                                    height: cards.height
                                    contentWidth: cards.width
                                    flickableDirection: Flickable.HorizontalFlick
                                    boundsBehavior: Flickable.StopAtBounds
                                    clip: true
                                    Row {
                                        id: cards
                                        Repeater {
                                            model: shelf.modelData[1]
                                            MusicCard {
                                                required property var modelData
                                                g: modelData
                                                onPicked: root.play(modelData, 0)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Lb { visible: root.spFoundGroups.length > 0 && root.libShown.length > 0; x: 8; topPadding: 12; px: 10; text: "in your library" }
                        Repeater {
                            model: root.libShown
                            Column {
                                id: hit
                                required property var modelData
                                width: fCol.width
                                spacing: 2
                                MusicLibRow {
                                    width: parent.width
                                    g: hit.modelData.g
                                    sub: `${root.lineOf(hit.modelData.g)}${hit.modelData.hits.length < hit.modelData.g.tracks.length ? ` · ${hit.modelData.hits.length} found` : ""}`
                                    live: root.isLive(hit.modelData.g)
                                    onPicked: root.openGroup(hit.modelData.g)
                                }
                                Repeater {
                                    model: hit.modelData.hits
                                    MusicTrack {
                                        required property var modelData
                                        width: fCol.width
                                        t: modelData
                                        g: hit.modelData.g
                                        no: "·"
                                        now: root.now
                                        playing: root.spOn ? !!root.spNow.playing : (root.pl?.isPlaying ?? false)
                                        listed: root.listed
                                        liked: root.liked
                                        onPicked: i => root.play(hit.modelData.g, i)
                                        onAdd: (paths, what) => { root.adding = { paths, what }; pick.focusField(); }
                                        onDrop: i => root.dropFrom(hit.modelData.g.list, i)
                                        onQueued: path => root.spRun(["do", "queue", path])
                                        onHearted: (path, on) => root.spRun([on ? "like" : "unlike", path])
                                    }
                                }
                            }
                        }
                        Lb {
                            visible: root.shown.length === 0 && !(root.spSearchKey && !root.spFound)
                            width: fCol.width
                            topPadding: 40
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            text: root.emptyNote
                        }
                    }
                }

                // the queue (Spotify): what plays, then what plays next; a tap on one skips there
                Flickable {
                    id: queue
                    anchors.fill: parent
                    visible: !root.settings && root.queueOpen
                    clip: true
                    contentHeight: qCol.height + 12
                    boundsBehavior: Flickable.StopAtBounds
                    Column {
                        id: qCol
                        width: queue.width
                        spacing: 2
                        Lb { x: 8; topPadding: 4; bottomPadding: 6; px: 10; text: "now playing" }
                        Rectangle {
                            visible: root.spOn
                            width: qCol.width
                            height: 56
                            radius: Theme.corner(22)
                            color: Theme.s2
                            Art { id: qNowArt; x: 8; anchors.verticalCenter: parent.verticalCenter; width: 40; height: 40; step: 2; url: root.spNow.art ?? "" }
                            Column {
                                anchors { left: qNowArt.right; leftMargin: 12; right: qNowLen.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: root.spNow.title ?? ""; font { family: Theme.ui; pixelSize: 14; weight: Font.DemiBold } color: Theme.accent }
                                Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: root.spNow.artist ?? ""; font { family: Theme.ui; pixelSize: 12 } color: Theme.grey }
                            }
                            Lb { id: qNowLen; anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter } px: 10; text: Media.time((root.spNow.dur ?? 0) / 1000) }
                        }
                        Lb { visible: !root.spOn; x: 8; width: qCol.width - 16; wrapMode: Text.Wrap; px: 9; text: "the queue is Spotify's: play something from Spotify" }
                        Lb { visible: root.spOn; x: 8; topPadding: 14; bottomPadding: 6; px: 10; text: root.spQueue.length ? "next up" : "nothing next" }
                        Repeater {
                            model: root.spOn ? root.spQueue : []
                            Rectangle {
                                id: qRow
                                required property var modelData
                                required property int index
                                width: qCol.width
                                height: 52
                                radius: Theme.corner(22)
                                color: qTap.pressed ? Theme.s3 : qHov.hovered ? Theme.s2 : "transparent"
                                TapHandler { id: qTap; onTapped: root.spRun(["do", "skip", String(qRow.index + 1)]) }
                                HoverHandler { id: qHov; cursorShape: Qt.PointingHandCursor }
                                Lb { id: qNo; x: 8; width: 30; horizontalAlignment: Text.AlignHCenter; anchors.verticalCenter: parent.verticalCenter; px: 10; text: String(qRow.index + 1).padStart(2, "0") }
                                Art { id: qArt; anchors { left: qNo.right; leftMargin: 6; verticalCenter: parent.verticalCenter } width: 36; height: 36; step: 2; url: qRow.modelData.art }
                                Column {
                                    anchors { left: qArt.right; leftMargin: 12; right: qLen.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                    Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: qRow.modelData.title; font { family: Theme.ui; pixelSize: 14 } color: Theme.fg }
                                    Text { width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText; text: qRow.modelData.artist; font { family: Theme.ui; pixelSize: 12 } color: Theme.grey }
                                }
                                Lb { id: qLen; anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter } px: 10; text: Media.time(qRow.modelData.dur) }
                            }
                        }
                    }
                }

                // настройки: вместо открытого в середине, своя прокрутка (форма входа длиннее, чем помещается)
                Flickable {
                    id: prefs
                    visible: root.settings
                    anchors { fill: parent; leftMargin: 8; rightMargin: 6 }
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

                // the picker: over the middle, at the bottom; a tap on the dimmed rest closes it
                Rectangle {
                    anchors.fill: parent
                    visible: !!root.adding
                    radius: Theme.corner(24)
                    color: Theme.fade(Theme.s1, 0.7)
                    MouseArea { anchors.fill: parent; onClicked: root.adding = null }
                }
                MusicPick {
                    id: pick
                    visible: !!root.adding
                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                    what: root.adding?.what ?? ""
                    paths: root.adding?.paths ?? []
                    lists: root.lists
                    onPicked: i => { root.addTo(i, paths); root.adding = null; }
                    onCreated: name => { root.newList(name, paths); root.adding = null; }
                    onDismissed: root.adding = null
                }
            }

            // what plays, along the bottom
            MusicBar {
                id: bar
                anchors { left: parent.left; leftMargin: 14; right: parent.right; rightMargin: 14; bottom: parent.bottom; bottomMargin: 14 }
                pl: root.pl
                plPos: root.pos
                spot: root.spOn
                sp: root.spNow
                spPos: root.spPos
                devices: root.spDevices
                liked: root.liked
                queueOpen: root.queueOpen
                onSpDo: (action, arg) => root.spRun(["do", action].concat(arg ? [arg] : []))
                onSpLike: (uri, on) => root.spRun([on ? "like" : "unlike", uri])
                onSpTransfer: id => root.spRun(["transfer", id])
                onDevicesWanted: spDevicesProc.running = true
                onQueueToggled: { root.queueOpen = !root.queueOpen; if (root.queueOpen) root.settings = false; }
            }
        }
    }
}
