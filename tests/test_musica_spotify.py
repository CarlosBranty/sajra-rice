"""Tests of config/bin/musica-spotify against a fake Spotify Web API: the library it caches for the music panel, its
login pieces (PKCE), token refresh, and how it starts playback on the spotifyd device.
    python3 -m unittest discover -s tests -v
"""
import base64
import datetime
import io
import tarfile
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "config" / "bin" / "musica-spotify"


def load():
    sys.dont_write_bytecode = True  # no __pycache__ next to the script (config/bin is linked into ~/.local/bin)
    loader = importlib.machinery.SourceFileLoader("musica_spotify", str(SCRIPT))
    spec = importlib.util.spec_from_loader("musica_spotify", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


ms = load()


def read(path):
    with open(path) as f:
        return json.load(f)
API = "https://api.spotify.com/v1"


def track(i, album="a1", **kw):
    t = {
        "type": "track", "id": f"t{i}", "uri": f"spotify:track:t{i}", "name": f"Song {i}", "is_local": False,
        "artists": [{"name": "Artist"}, {"name": "Guest"}], "track_number": i, "disc_number": 1, "duration_ms": 61500,
        "album": {"id": album, "uri": f"spotify:album:{album}", "name": f"Album {album}", "artists": [{"name": "Band"}],
                  "images": [{"url": "https://i/640", "width": 640}, {"url": "https://i/300", "width": 300}, {"url": "https://i/64", "width": 64}]},
    }
    t.update(kw)
    return t


class FakeApi:
    """Answers GETs from a table of path → JSON (a path may carry its query); records every call."""

    def __init__(self, routes):
        self.routes, self.calls = routes, []

    def __call__(self, method, url, token=None, body=None, form=None):
        self.calls.append((method, url, body, form))
        path = url[len(API):] if url.startswith(API) else url
        if (method, path) in self.routes:
            r = self.routes[(method, path)]
            return r if isinstance(r, tuple) else (200, r)
        if method == "GET" and path in self.routes:
            r = self.routes[path]
            return r if isinstance(r, tuple) else (200, r)
        return 404, {"error": {"status": 404, "message": "not found"}}


LIBRARY = {
    "/me": {"id": "u1", "display_name": "Carlos"},
    "/me/tracks?limit=50": {"items": [{"track": track(1)}], "next": API + "/me/tracks?offset=50&limit=50"},
    "/me/tracks?offset=50&limit=50": {"items": [{"track": track(2, album="a2")}, {"track": track(9, is_local=True)}], "next": None},
    "/me/albums?limit=50": {"items": [{"album": {
        "id": "a3", "uri": "spotify:album:a3", "name": "Album a3", "artists": [{"name": "Other"}], "images": [],
        "tracks": {"items": [{k: v for k, v in track(3, album="a3").items() if k != "album"}], "next": API + "/albums/a3/tracks?offset=50"}}}],
        "next": None},
    "/albums/a3/tracks?offset=50": {"items": [{k: v for k, v in track(4, album="a3").items() if k != "album"}], "next": None},
    "/me/playlists?limit=50": {"items": [
        {"id": "p1", "uri": "spotify:playlist:p1", "name": "Mine", "owner": {"id": "u1"}, "collaborative": False,
         "images": [{"url": "https://i/p1", "width": 300}]},
        {"id": "p2", "uri": "spotify:playlist:p2", "name": "Followed", "owner": {"id": "spotify"}, "collaborative": False, "images": []},
        {"id": "p3", "uri": "spotify:playlist:p3", "name": "Shared", "owner": {"id": "friend"}, "collaborative": True, "images": []},
    ], "next": None},
    # February 2026: /items, and each entry's track under "item" (older answers had "track")
    "/playlists/p1/items?limit=50": {"items": [{"item": track(1)}, {"item": {"type": "episode", "id": "e1", "uri": "spotify:episode:e1"}}, {"item": None}], "next": None},
    "/playlists/p3/items?limit=50": {"items": [{"track": track(5, album="a5")}], "next": None},
}


class Library(unittest.TestCase):
    def setUp(self):
        self.api = FakeApi(LIBRARY)
        self.lib = ms.build_library(ms.Client(self.api, lambda: "tok"))

    def test_every_saved_song_album_track_and_own_playlist_song_once(self):
        self.assertEqual(sorted(t["id"] for t in self.lib["tracks"]), ["t1", "t2", "t3", "t4", "t5"])

    def test_a_song_carries_what_the_panel_groups_and_plays_by(self):
        t1 = next(t for t in self.lib["tracks"] if t["id"] == "t1")
        self.assertEqual(t1, {
            "id": "t1", "path": "spotify:track:t1", "title": "Song 1", "artist": "Artist, Guest", "albumArtist": "Band",
            "album": "Album a1", "albumUri": "spotify:album:a1", "folder": "Band/Album a1", "track": 1, "disc": 1,
            "dur": 62, "art": "https://i/300",
        })

    def test_album_tracks_take_the_album_from_the_saved_album(self):
        t4 = next(t for t in self.lib["tracks"] if t["id"] == "t4")
        self.assertEqual((t4["album"], t4["albumArtist"], t4["albumUri"], t4["art"]), ("Album a3", "Other", "spotify:album:a3", ""))

    def test_liked_songs_first_then_playlists_with_songs_only_when_readable(self):
        lists = self.lib["lists"]
        self.assertEqual([(l["name"], l["uri"], l["tracks"]) for l in lists], [
            ("Liked Songs", "spotify:user:u1:collection", ["spotify:track:t1", "spotify:track:t2"]),
            ("Mine", "spotify:playlist:p1", ["spotify:track:t1"]),
            # someone else's playlist: dev-mode apps can't read its songs, it still plays as a whole
            ("Followed", "spotify:playlist:p2", None),
            ("Shared", "spotify:playlist:p3", ["spotify:track:t5"]),
        ])
        self.assertEqual(lists[1]["art"], "https://i/p1")
        gets = [u for m, u, *_ in self.api.calls if m == "GET"]
        self.assertFalse(any("/playlists/p2/" in u for u in gets), "a followed playlist's items are never asked for")

    def test_user(self):
        self.assertEqual((self.lib["user"], self.lib["userId"]), ("Carlos", "u1"))


class Errors(unittest.TestCase):
    def test_an_api_error_carries_status_and_message(self):
        api = FakeApi({"/me": (403, {"error": {"status": 403, "message": "User not registered in the Developer Dashboard"}})})
        with self.assertRaises(ms.ApiError) as e:
            ms.build_library(ms.Client(api, lambda: "tok"))
        self.assertEqual(e.exception.status, 403)
        self.assertIn("Developer Dashboard", str(e.exception))

    def test_sync_keeps_the_last_library_when_the_network_fails(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "spotify.json")
            ms.write_json(out, {"user": "Carlos", "tracks": [{"id": "t1"}], "lists": [{"name": "Mine"}]})
            ms.save_failure(out, ms.ApiError(0, "unreachable"))
            self.assertEqual(read(out), {"user": "Carlos", "tracks": [{"id": "t1"}], "lists": [{"name": "Mine"}], "error": "unreachable"})
            ms.save_failure(out, ms.ApiError(401, "expired"))
            self.assertEqual(read(out), {"user": "Carlos", "tracks": [], "lists": [], "error": "login_expired"})


class Login(unittest.TestCase):
    def test_pkce_challenge_is_the_verifiers_sha256_in_base64url(self):
        v, c = ms.pkce()
        self.assertTrue(43 <= len(v) <= 128)
        self.assertEqual(c, base64.urlsafe_b64encode(hashlib.sha256(v.encode()).digest()).rstrip(b"=").decode())

    def test_authorize_url_asks_for_the_library_and_the_player_with_a_loopback_redirect(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(ms.authorize_url("cid", "chal", "st")).query)
        self.assertEqual(q["client_id"], ["cid"])
        self.assertEqual(q["redirect_uri"], ["http://127.0.0.1:8989/callback"])
        self.assertEqual((q["code_challenge"], q["code_challenge_method"], q["state"]), (["chal"], ["S256"], ["st"]))
        for s in ("user-library-read", "playlist-read-private", "playlist-read-collaborative", "user-read-playback-state", "user-modify-playback-state"):
            self.assertIn(s, q["scope"][0].split())

    def test_an_expired_token_is_refreshed_and_saved(self):
        api = FakeApi({("POST", ms.TOKEN_URL): (200, {"access_token": "new", "expires_in": 3600})})
        with tempfile.TemporaryDirectory() as d:
            conf = os.path.join(d, "spotify.json")
            ms.write_json(conf, {"client_id": "cid", "access_token": "old", "refresh_token": "r1", "expires_at": 100})
            self.assertEqual(ms.access_token(conf, api, now=1000), "new")
            saved = read(conf)
            self.assertEqual((saved["access_token"], saved["refresh_token"], saved["expires_at"]), ("new", "r1", 1000 + 3600 - 60))
            self.assertEqual(api.calls[0][3], {"grant_type": "refresh_token", "refresh_token": "r1", "client_id": "cid"})
            self.assertEqual(oct(os.stat(conf).st_mode & 0o777), "0o600")

    def test_a_fresh_token_is_used_as_is(self):
        api = FakeApi({})
        with tempfile.TemporaryDirectory() as d:
            conf = os.path.join(d, "spotify.json")
            ms.write_json(conf, {"client_id": "cid", "access_token": "tok", "refresh_token": "r1", "expires_at": 5000})
            self.assertEqual(ms.access_token(conf, api, now=1000), "tok")
            self.assertEqual(api.calls, [])


class Callback(unittest.TestCase):
    """The loopback server: only this sign-in's state ends it; Spotify's error is shown escaped."""

    def serve(self, state):
        srv, got = ms.callback_server(state, port=0)
        t = threading.Thread(target=ms.wait_for_code, args=(srv, got, 10), daemon=True)
        base = f"http://127.0.0.1:{srv.server_address[1]}"
        return srv, got, t, base

    def get(self, url):
        try:
            with urllib.request.urlopen(url, timeout=5) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, ""

    def test_requests_without_the_state_are_turned_away_and_the_right_one_ends_it(self):
        srv, got, t, base = self.serve("st")
        srv_thread = threading.Thread(target=srv.serve_forever, daemon=True)
        srv_thread.start()
        try:
            self.assertEqual(self.get(base + "/callback?code=evil")[0], 400)
            self.assertEqual(self.get(base + "/callback?state=other&code=evil")[0], 400)
            self.assertEqual(self.get(base + "/elsewhere?state=st&code=x")[0], 400)
            self.assertEqual(got, {})
            status, body = self.get(base + "/callback?state=st&code=good")
            self.assertEqual((status, got), (200, {"code": "good"}))
            self.assertIn("connected", body)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_spotifys_error_ends_it_and_is_escaped(self):
        srv, got, t, base = self.serve("st")
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        try:
            status, body = self.get(base + "/callback?state=st&error=" + urllib.parse.quote("<b>access_denied</b>"))
            self.assertEqual((status, got), (200, {"error": "<b>access_denied</b>"}))
            self.assertIn("&lt;b&gt;access_denied&lt;/b&gt;", body)
            self.assertNotIn("<b>", body)
        finally:
            srv.shutdown()
            srv.server_close()


class Files(unittest.TestCase):
    def test_private_files_are_0600_and_leave_no_temp_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "sub", "spotify.json")
            ms.write_json(p, {"a": 1})
            ms.write_json(p, {"a": 2})
            self.assertEqual((read(p), oct(os.stat(p).st_mode & 0o777)), ({"a": 2}, "0o600"))
            self.assertEqual(os.listdir(os.path.dirname(p)), ["spotify.json"])


class Play(unittest.TestCase):
    def test_body_for_an_album_or_playlist_starting_at_a_song(self):
        self.assertEqual(ms.play_body(context="spotify:album:a1", offset="spotify:track:t2"),
                         {"context_uri": "spotify:album:a1", "offset": {"uri": "spotify:track:t2"}})
        self.assertEqual(ms.play_body(context="spotify:playlist:p2"), {"context_uri": "spotify:playlist:p2"})

    def test_body_for_loose_songs_starts_at_the_first_and_keeps_at_most_100(self):
        uris = [f"spotify:track:t{i}" for i in range(150)]
        self.assertEqual(ms.play_body(uris=uris[:3]), {"uris": uris[:3]})
        self.assertEqual(ms.play_body(uris=uris), {"uris": uris[:100]})

    def test_the_device_is_found_by_name(self):
        devs = [{"id": "d1", "name": "Phone"}, {"id": "d2", "name": "glyph"}]
        self.assertEqual(ms.pick_device(devs, "glyph")["id"], "d2")
        self.assertEqual(ms.pick_device(devs, "GLYPH")["id"], "d2")
        self.assertIsNone(ms.pick_device(devs, "laptop"))

    def test_play_starts_on_the_spotifyd_device(self):
        api = FakeApi({
            "/me/player/devices": {"devices": [{"id": "d2", "name": "glyph", "is_active": True}]},
            ("PUT", "/me/player/play?device_id=d2"): (204, None),
        })
        ms.play(ms.Client(api, lambda: "tok"), "glyph", ms.play_body(context="spotify:album:a1"), start=lambda: self.fail("already running"))
        self.assertEqual(api.calls[-1][:3], ("PUT", API + "/me/player/play?device_id=d2", {"context_uri": "spotify:album:a1"}))

    def test_an_idle_device_gets_the_session_before_the_play(self):
        # spotifyd refuses a play while it isn't the active device ("Restriction violated")
        api = FakeApi({
            "/me/player/devices": {"devices": [{"id": "d2", "name": "glyph", "is_active": False}]},
            ("PUT", "/me/player"): (204, None),
            ("PUT", "/me/player/play?device_id=d2"): (204, None),
        })
        ms.play(ms.Client(api, lambda: "tok"), "glyph", ms.play_body(context="spotify:album:a1"), start=lambda: None, wait=0)
        self.assertEqual([(m, u, b) for m, u, b, _ in api.calls if m == "PUT"], [
            ("PUT", API + "/me/player", {"device_ids": ["d2"], "play": False}),
            ("PUT", API + "/me/player/play?device_id=d2", {"context_uri": "spotify:album:a1"}),
        ])

    def test_an_active_device_is_told_to_play_straight_away(self):
        api = FakeApi({
            "/me/player/devices": {"devices": [{"id": "d2", "name": "glyph", "is_active": True}]},
            ("PUT", "/me/player/play?device_id=d2"): (204, None),
        })
        ms.play(ms.Client(api, lambda: "tok"), "glyph", ms.play_body(context="spotify:album:a1"), start=lambda: None)
        self.assertEqual([u for m, u, *_ in api.calls if m == "PUT"], [API + "/me/player/play?device_id=d2"])

    def test_answers_that_are_not_json_count_as_empty(self):
        # PUT /me/player/shuffle answers 200 with a bare id, not JSON
        self.assertIsNone(ms.parse_body(b"3c2f1e"))
        self.assertIsNone(ms.parse_body(b"  "))
        self.assertEqual(ms.parse_body(b'{"a": 1}'), {"a": 1})

    def test_a_refusal_says_what_spotify_said(self):
        self.assertEqual(ms.play_error(ms.ApiError(403, "Player command failed: Restriction violated")),
                         "Spotify refused to play: Player command failed: Restriction violated")
        self.assertIn("Premium", ms.play_error(ms.ApiError(403, "Player command failed: Premium required")))
        self.assertEqual(ms.play_error(ms.ApiError(0, "unreachable")), "play failed: unreachable")

    def test_play_starts_spotifyd_and_waits_for_its_device(self):
        seen = {"n": 0}

        def devices(method, url, token=None, body=None, form=None):
            if url.endswith("/me/player/devices"):
                seen["n"] += 1
                return 200, {"devices": [{"id": "d2", "name": "glyph"}] if seen["n"] >= 3 else []}
            return 204, None
        started = []
        ms.play(ms.Client(devices, lambda: "tok"), "glyph", {"uris": ["spotify:track:t1"]}, start=lambda: started.append(1), wait=0)
        self.assertEqual((started, seen["n"]), ([1], 3))

    def test_play_without_the_device_says_how_to_get_it_and_leaves_mpv_alone(self):
        api = FakeApi({"/me/player/devices": {"devices": []}})
        stopped = []
        with self.assertRaises(SystemExit) as e:
            ms.play(ms.Client(api, lambda: "tok"), "glyph", {"uris": ["spotify:track:t1"]}, start=lambda: None, wait=0, tries=2, started=lambda: stopped.append(1))
        self.assertIn('pick "glyph" once in a Spotify app', str(e.exception))
        self.assertEqual(stopped, [], "the music already playing keeps playing when Spotify can't")

    def test_mpv_stops_once_spotify_took_the_play(self):
        order = []

        def api(method, url, token=None, body=None, form=None):
            order.append(method)
            return (200, {"devices": [{"id": "d2", "name": "glyph", "is_active": True}]}) if method == "GET" else (204, None)
        ms.play(ms.Client(api, lambda: "tok"), "glyph", {"uris": ["spotify:track:t1"]}, start=lambda: None, started=lambda: order.append("stop"))
        self.assertEqual(order, ["GET", "PUT", "stop"])

    def test_a_refused_play_leaves_mpv_playing(self):
        api = FakeApi({
            "/me/player/devices": {"devices": [{"id": "d2", "name": "glyph"}]},
            ("PUT", "/me/player/play?device_id=d2"): (502, {"error": {"status": 502, "message": "Bad gateway"}}),
        })
        stopped = []
        with self.assertRaises(ms.ApiError):
            ms.play(ms.Client(api, lambda: "tok"), "glyph", {"uris": ["spotify:track:t1"]}, start=lambda: None, started=lambda: stopped.append(1))
        self.assertEqual(stopped, [])

    def test_play_signed_out_never_stops_mpv(self):
        with tempfile.TemporaryDirectory() as d:
            env = {**os.environ, "XDG_CONFIG_HOME": d, "XDG_CACHE_HOME": d, "PATH": d}
            with open(os.path.join(d, "pkill"), "w") as f:
                f.write(f"#!/bin/sh\necho called > {d}/pkill.log\n")
            os.chmod(os.path.join(d, "pkill"), 0o755)
            r = subprocess.run([sys.executable, str(SCRIPT), "play", "spotify:track:t1"], env=env, capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)
            self.assertIn("not signed in", r.stderr)
            self.assertFalse(os.path.exists(os.path.join(d, "pkill.log")))

    def test_shuffle_is_set_after_playback_starts(self):
        api = FakeApi({
            "/me/player/devices": {"devices": [{"id": "d2", "name": "glyph", "is_active": True}]},
            ("PUT", "/me/player/play?device_id=d2"): (204, None),
            ("PUT", "/me/player/shuffle?state=true&device_id=d2"): (204, None),
        })
        ms.play(ms.Client(api, lambda: "tok"), "glyph", {"context_uri": "spotify:user:u1:collection"}, shuffle=True, start=lambda: None)
        self.assertEqual([u for m, u, *_ in api.calls if m == "PUT"], [API + "/me/player/play?device_id=d2", API + "/me/player/shuffle?state=true&device_id=d2"])


def fake_soloist(build, log):
    """A stand-in for Spotify's soloist binary: prints its version and records how it was called (and its stdin)."""
    return f"""#!/bin/sh
if [ "$1" = -V ] || [ "$1" = --version ]; then echo "soloist 2.0.0.5 build 1 ({build}) (gabc) (linux/x86_64)"; exit 0; fi
printf '%s\\n' "$*" >> {log}
[ "$1" = setup-api-key ] && cat >> {log}.stdin
exit 0
"""


def tarball(script):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        data = script.encode()
        info = tarfile.TarInfo("soloist")
        info.size, info.mode = len(data), 0o555
        tar.addfile(info, io.BytesIO(data))
        notes = b"# changelog"
        info = tarfile.TarInfo("CHANGELOG.md")
        info.size = len(notes)
        tar.addfile(info, io.BytesIO(notes))
    return buf.getvalue()


class Soloist(unittest.TestCase):
    """The player: Spotify's own headless client, downloaded on this machine, renewed before its 90 days run out."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = self.tmp.name
        self.paths = ms.SoloistPaths(home=os.path.join(d, "soloist"), cache=os.path.join(d, "cache"), unit=os.path.join(d, "units", "musica-soloist.service"))
        self.log = os.path.join(d, "calls.log")

    def tearDown(self):
        self.tmp.cleanup()

    def test_build_date_and_days_left_come_from_the_version(self):
        v = "soloist 2.0.0.5 build 1796407327 (20261204) (g9ed23c064a) (linux/x86_64)"
        self.assertEqual(ms.build_date(v), datetime.date(2026, 12, 4))
        self.assertEqual(ms.days_left(v, today=datetime.date(2026, 12, 5)), 89)
        self.assertEqual(ms.days_left(v, today=datetime.date(2027, 3, 10)), -6)
        self.assertIsNone(ms.build_date("soloist without a date"))

    def test_update_installs_the_downloaded_build_and_keeps_the_previous_one(self):
        for n, build in enumerate(["20261001", "20261204", "20270301"]):
            r = ms.soloist_update(self.paths, fetch=lambda: tarball(fake_soloist(build, self.log)), today=datetime.date(2027, 3, 2))
            self.assertEqual(r, f"soloist build {build} installed")
            self.assertIn(f"({build})", subprocess.run([self.paths.bin, "-V"], capture_output=True, text=True).stdout)
        self.assertEqual(sorted(os.listdir(self.paths.builds)), ["20261204", "20270301"])

    def test_update_if_old_leaves_a_fresh_build_alone_and_renews_one_about_to_expire(self):
        ms.soloist_update(self.paths, fetch=lambda: tarball(fake_soloist("20261204", self.log)), today=datetime.date(2026, 12, 5))
        fetched = []
        def fetch():
            fetched.append(1)
            return tarball(fake_soloist("20270201", self.log))
        self.assertEqual(ms.soloist_update(self.paths, fetch=fetch, today=datetime.date(2026, 12, 20), if_old=True), "soloist build 20261204 is current (74 days left)")
        self.assertEqual(fetched, [])
        self.assertEqual(ms.soloist_update(self.paths, fetch=fetch, today=datetime.date(2027, 2, 10), if_old=True), "soloist build 20270201 installed")

    def test_a_download_that_isnt_soloist_changes_nothing(self):
        ms.soloist_update(self.paths, fetch=lambda: tarball(fake_soloist("20261204", self.log)), today=datetime.date(2026, 12, 5))
        with self.assertRaises(SystemExit):
            ms.soloist_update(self.paths, fetch=lambda: b"<html>not found</html>", today=datetime.date(2026, 12, 5))
        with self.assertRaises(SystemExit):
            ms.soloist_update(self.paths, fetch=lambda: tarball("#!/bin/sh\necho nope\n"), today=datetime.date(2026, 12, 5))
        self.assertIn("(20261204)", subprocess.run([self.paths.bin, "-V"], capture_output=True, text=True).stdout)

    def test_the_key_goes_to_soloist_on_stdin_never_on_its_command_line(self):
        ms.soloist_update(self.paths, fetch=lambda: tarball(fake_soloist("20261204", self.log)), today=datetime.date(2026, 12, 5))
        ms.soloist_key(self.paths, "sk-secret-123\n")
        with open(self.log) as f:
            argv = f.read()
        with open(self.log + ".stdin") as f:
            given = f.read()
        self.assertEqual(argv, f"setup-api-key --data-dir {self.paths.data}\n")
        self.assertEqual(given.strip(), "sk-secret-123")
        with self.assertRaises(SystemExit):
            ms.soloist_key(self.paths, "  \n")

    def test_the_service_runs_soloist_as_glyph_with_local_control_and_stops_on_an_expired_build(self):
        unit = ms.soloist_unit(self.paths, updater="/home/u/.local/bin/musica-spotify")
        self.assertIn(f"ExecStart={self.paths.bin} -n glyph -D {self.paths.data} -C {self.paths.cache} -z 512 -w 127.0.0.1:0", unit)
        self.assertIn("ExecStartPre=-/home/u/.local/bin/musica-spotify soloist-update --if-old", unit)
        self.assertIn("RestartPreventExitStatus=10", unit)
        self.assertNotIn("-k", unit.split("ExecStart=")[1].split("\n")[0].split())
        self.assertNotIn("api-key", unit)

    def test_ctl_reaches_the_running_soloist_through_its_data_dir(self):
        self.assertEqual(ms.ctl_argv(self.paths, ["now", "--json"]), [self.paths.bin, "ctl", "-D", self.paths.data, "now", "--json"])


SOLOIST_NOW = {"type": "playback_state", "status": "playing", "item": {"uri": "spotify:track:t1", "entity_type": "track", "decorations": {
    "identity": {"name": "Song 1"}, "visual_identity": {"cover": [{"url": "https://i/s", "size": "small"}, {"url": "https://i/d", "size": "default"}, {"url": "https://i/l", "size": "large"}]},
    "parent": {"entity": {"uri": "spotify:album:a1", "entity_type": "album", "decorations": {"identity": {"name": "Album a1"}}}},
    "creators": [{"entity": {"decorations": {"identity": {"name": "Artist"}}}}, {"entity": {"decorations": {"identity": {"name": "Guest"}}}}],
    "playback": {"duration_ms": 194229}}},
    "context": {"uri": "spotify:playlist:p1", "decorations": {"identity": {"name": "Mine"}}},
    "position": {"position_ms": 114719, "timestamp_ms": 1796519309735, "speed": 1}, "volume": 100, "is_active": True,
    "options": {"shuffle": True, "repeat": "off"}}

API_NOW = {"is_playing": False, "progress_ms": 5000, "shuffle_state": False, "repeat_state": "context",
           "device": {"id": "ph", "name": "Phone", "volume_percent": 40},
           "context": {"uri": "spotify:album:a1"}, "item": track(1)}


class Now(unittest.TestCase):
    """What plays, the same shape whether it comes from Soloist here or from another device through the Web API."""

    def test_from_soloist(self):
        self.assertEqual(ms.now_from_soloist(SOLOIST_NOW), {
            "src": "soloist", "playing": True, "uri": "spotify:track:t1", "title": "Song 1", "artist": "Artist, Guest",
            "album": "Album a1", "albumUri": "spotify:album:a1", "art": "https://i/d", "ctx": "spotify:playlist:p1", "ctxName": "Mine",
            "pos": 114719, "at": 1796519309735, "speed": 1, "dur": 194229, "shuffle": True, "repeat": "off", "volume": 100,
            "device": "glyph", "deviceId": ""})

    def test_from_another_device(self):
        self.assertEqual(ms.now_from_api(API_NOW, now_ms=1000), {
            "src": "api", "playing": False, "uri": "spotify:track:t1", "title": "Song 1", "artist": "Artist, Guest",
            "album": "Album a1", "albumUri": "spotify:album:a1", "art": "https://i/300", "ctx": "spotify:album:a1", "ctxName": "",
            "pos": 5000, "at": 1000, "speed": 0, "dur": 61500, "shuffle": False, "repeat": "context", "volume": 40,
            "device": "Phone", "deviceId": "ph"})

    def test_nothing_anywhere(self):
        self.assertEqual(ms.now_from_api(None, now_ms=1), {"src": "none"})


class Do(unittest.TestCase):
    """Controls go to Soloist here when it has the session, else to the device that has it through the Web API."""

    def run_do(self, action, arg, now):
        api, ctl = FakeApi({}), []
        api.routes.update({(m, p): (204, None) for m, p in [
            ("PUT", "/me/player/pause"), ("PUT", "/me/player/play"), ("POST", "/me/player/next"), ("POST", "/me/player/previous"),
            ("PUT", "/me/player/seek?position_ms=30000"), ("PUT", "/me/player/volume?volume_percent=55"),
            ("PUT", "/me/player/shuffle?state=true"), ("PUT", "/me/player/repeat?state=track"),
            ("POST", "/me/player/queue?uri=spotify%3Atrack%3At9")]})
        ms.do_action(action, arg, now, ms.Client(api, lambda: "tok"), ctl.append)
        return [(m, u[len(API):]) for m, u, *_ in api.calls], ctl

    def test_here_on_soloist(self):
        here = {"src": "soloist", "playing": True}
        self.assertEqual(self.run_do("toggle", None, here), ([], [["pause"]]))
        self.assertEqual(self.run_do("toggle", None, {**here, "playing": False}), ([], [["play"]]))
        self.assertEqual(self.run_do("next", None, here), ([], [["next"]]))
        self.assertEqual(self.run_do("prev", None, here), ([], [["prev"]]))
        self.assertEqual(self.run_do("seek", "30000", here), ([], [["seek", "30000"]]))
        self.assertEqual(self.run_do("volume", "55", here), ([], [["volume", "55"]]))
        self.assertEqual(self.run_do("shuffle", "on", here), ([], [["shuffle", "on"]]))
        self.assertEqual(self.run_do("repeat", "track", here), ([], [["repeat", "track"]]))
        self.assertEqual(self.run_do("queue", "spotify:track:t9", here), ([], [["add-to-queue", "spotify:track:t9"]]))

    def test_on_another_device_through_the_web_api(self):
        there = {"src": "api", "playing": True}
        self.assertEqual(self.run_do("toggle", None, there)[0], [("PUT", "/me/player/pause")])
        self.assertEqual(self.run_do("toggle", None, {**there, "playing": False})[0], [("PUT", "/me/player/play")])
        self.assertEqual(self.run_do("next", None, there)[0], [("POST", "/me/player/next")])
        self.assertEqual(self.run_do("prev", None, there)[0], [("POST", "/me/player/previous")])
        self.assertEqual(self.run_do("seek", "30000", there)[0], [("PUT", "/me/player/seek?position_ms=30000")])
        self.assertEqual(self.run_do("volume", "55", there)[0], [("PUT", "/me/player/volume?volume_percent=55")])
        self.assertEqual(self.run_do("shuffle", "on", there)[0], [("PUT", "/me/player/shuffle?state=true")])
        self.assertEqual(self.run_do("repeat", "track", there)[0], [("PUT", "/me/player/repeat?state=track")])
        self.assertEqual(self.run_do("queue", "spotify:track:t9", there)[0], [("POST", "/me/player/queue?uri=spotify%3Atrack%3At9")])

    def test_skip_moves_on_to_a_song_further_down_the_queue(self):
        # no endpoint plays the n-th queued song: skipping n times gets there, here and on another device
        api, ctl = FakeApi({("POST", "/me/player/next"): (204, None)}), []
        ms.do_action("skip", "3", {"src": "soloist"}, ms.Client(api, lambda: "tok"), ctl.append, wait=0)
        self.assertEqual((ctl, api.calls), ([["next"], ["next"], ["next"]], []))
        ms.do_action("skip", "2", {"src": "api"}, ms.Client(api, lambda: "tok"), ctl.append, wait=0)
        self.assertEqual([(m, u[len(API):]) for m, u, *_ in api.calls], [("POST", "/me/player/next")] * 2)

    def test_bad_arguments_are_refused_before_anything_is_sent(self):
        for action, arg in [("seek", "x"), ("volume", "150"), ("shuffle", "maybe"), ("repeat", "all"), ("queue", "https://evil"), ("dance", None), ("skip", "0"), ("skip", "51"), ("skip", "x")]:
            with self.assertRaises(SystemExit):
                self.run_do(action, arg, {"src": "soloist", "playing": True})


class Extras(unittest.TestCase):
    def test_queue_lists_whats_next(self):
        api = FakeApi({"/me/player/queue": {"currently_playing": track(1), "queue": [track(2, album="a2"), {"type": "episode", "uri": "spotify:episode:e", "name": "Ep"}]}})
        self.assertEqual(ms.get_queue(ms.Client(api, lambda: "tok")), [
            {"uri": "spotify:track:t2", "title": "Song 2", "artist": "Artist, Guest", "art": "https://i/300", "dur": 62}])

    def test_search_finds_artists_songs_albums_and_playlists_on_all_spotify(self):
        api = FakeApi({"/search?q=lo+fi&type=artist%2Ctrack%2Calbum%2Cplaylist&limit=10": {
            "artists": {"items": [{"uri": "spotify:artist:r1", "name": "Lofi Band", "images": [{"url": "https://i/r1", "width": 320}]}, None]},
            "tracks": {"items": [track(7, album="a7")]},
            "albums": {"items": [{"uri": "spotify:album:a8", "name": "Eight", "artists": [{"name": "Band"}], "images": [{"url": "https://i/a8", "width": 300}]}]},
            "playlists": {"items": [None, {"uri": "spotify:playlist:p9", "name": "Nine", "owner": {"display_name": "DJ"}, "images": []}]},
        }})
        r = ms.search(ms.Client(api, lambda: "tok"), "lo fi")
        self.assertEqual([t["path"] for t in r["tracks"]], ["spotify:track:t7"])
        self.assertEqual(r["tracks"][0]["albumUri"], "spotify:album:a7")
        self.assertEqual(r["albums"], [{"uri": "spotify:album:a8", "name": "Eight", "sub": "Band", "art": "https://i/a8"}])
        self.assertEqual(r["playlists"], [{"uri": "spotify:playlist:p9", "name": "Nine", "sub": "DJ", "art": ""}])
        # artists you don't follow too: one plays as itself, like its page's play button
        self.assertEqual(r["artists"], [{"uri": "spotify:artist:r1", "name": "Lofi Band", "sub": "", "art": "https://i/r1"}])

    def test_like_saves_to_the_library_and_puts_the_song_first_in_liked_songs(self):
        api = FakeApi({("PUT", "/me/library?uris=spotify%3Atrack%3At7"): (200, None), "/tracks/t7": track(7, album="a7")})
        lib = {"userId": "u1", "tracks": [{"id": "t1", "path": "spotify:track:t1"}],
               "lists": [{"name": "Liked Songs", "uri": "spotify:user:u1:collection", "tracks": ["spotify:track:t1"]}, {"name": "Mine", "tracks": []}]}
        lib = ms.like(ms.Client(api, lambda: "tok"), lib, "spotify:track:t7", True)
        self.assertEqual(lib["lists"][0]["tracks"], ["spotify:track:t7", "spotify:track:t1"])
        self.assertEqual([t["id"] for t in lib["tracks"]], ["t1", "t7"])
        api.routes[("DELETE", "/me/library?uris=spotify%3Atrack%3At1")] = (200, None)
        lib = ms.like(ms.Client(api, lambda: "tok"), lib, "spotify:track:t1", False)
        self.assertEqual(lib["lists"][0]["tracks"], ["spotify:track:t7"])

    def test_like_needs_the_new_permission(self):
        api = FakeApi({("PUT", "/me/library?uris=spotify%3Atrack%3At7"): (403, {"error": {"status": 403, "message": "Insufficient client scope"}})})
        with self.assertRaises(ms.ApiError) as e:
            ms.like(ms.Client(api, lambda: "tok"), {"lists": []}, "spotify:track:t7", True)
        self.assertIn("connect again", ms.scope_hint(e.exception))

    def test_devices_and_transfer(self):
        api = FakeApi({"/me/player/devices": {"devices": [{"id": "d1", "name": "glyph", "type": "Computer", "is_active": True, "volume_percent": 80},
                                                          {"id": "d2", "name": "Phone", "type": "Smartphone", "is_active": False, "volume_percent": None}]},
                       ("PUT", "/me/player"): (204, None)})
        c = ms.Client(api, lambda: "tok")
        self.assertEqual(ms.get_devices(c), [{"id": "d1", "name": "glyph", "type": "Computer", "active": True},
                                             {"id": "d2", "name": "Phone", "type": "Smartphone", "active": False}])
        ms.transfer(c, "d2")
        self.assertEqual(api.calls[-1][:3], ("PUT", API + "/me/player", {"device_ids": ["d2"], "play": True}))

    def test_sign_in_asks_for_saving_songs_and_reading_the_queue(self):
        scopes = urllib.parse.parse_qs(urllib.parse.urlparse(ms.authorize_url("c", "x", "s")).query)["scope"][0].split()
        self.assertIn("user-library-modify", scopes)
        self.assertIn("user-read-currently-playing", scopes)


if __name__ == "__main__":
    unittest.main()
