#!/usr/bin/env python3
"""Live (network) checks for spotifyDirect.py. Not part of the offline unit suite.

    python3 tests/live_spotify_direct.py            # fetch quality, pools, store-first, queue prefetch
    python3 tests/live_spotify_direct.py --player   # also exercises Play/Pause (restores the state)
"""
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1] / "package" / "contents" / "ui" / "tools"
sys.path.insert(0, str(TOOLS))
import lyricsStore as store  # noqa: E402
import spotifyDirect as sd  # noqa: E402

CLIENT_ID = "a05c9c9b5efb4ffbabba49030e71c63a"
FAILS = []


def check(cond, msg):
    print(("  PASS " if cond else "  FAIL ") + msg)
    if not cond:
        FAILS.append(msg)


TRACKS = [
    # (title as Spotify reports it, artists, album, duration_ms)
    ('City Of Stars - From "La La Land" Soundtrack', ["Ryan Gosling", "Emma Stone"],
     "La La Land (Original Motion Picture Soundtrack)", 149706),
    ("Bohemian Rhapsody - Remastered 2011", ["Queen"], "A Night At The Opera (2011 Remaster)", 354320),
    ("Umbrella", ["Rihanna", "JAY-Z"], "Good Girl Gone Bad: Reloaded", 275986),
    ("Blinding Lights", ["The Weeknd"], "After Hours", 200040),
    ("Peaches (feat. Daniel Caesar & Giveon)", ["Justin Bieber", "Daniel Caesar", "Giveon"], "Justice", 198082),
]


def test_fetch_quality(tmpdir):
    print("== fetch quality (fresh, bypassing caches) ==")
    for title, artists, album, dur in TRACKS:
        t0 = time.monotonic()
        lines, origin = sd.get_lyrics_for_track("", title, artists, album, dur, True, sd.FG_POOL, 5.0, tmpdir)
        dt = time.monotonic() - t0
        q = store.quality(lines, dur)
        print(f"  {title[:42]:42} origin={origin:6} {q} {dt:.2f}s")
        check(bool(lines) and q["lines"] >= 15 and q["coverage"] >= 0.6, f"{title}: complete lyrics")
        check(dt < 5.5, f"{title}: finished in {dt:.2f}s")
    q = store.quality(store.lookup(tmpdir, "City Of Stars", "Ryan Gosling")["lines"], 149706)
    check(q["lines"] >= 25 and q["wordSync"] >= 0.5, f"City Of Stars saved with word sync {q}")


def test_store_first_offline(tmpdir):
    print("== store first, zero network ==")
    real = socket.socket

    def no_net(*a, **k):
        raise OSError("network disabled by test")

    socket.socket = no_net
    try:
        t0 = time.monotonic()
        lines, origin = sd.get_lyrics_for_track("", 'City Of Stars - From "La La Land" Soundtrack',
                                                ["Ryan Gosling", "Emma Stone"], "", 149706, False, sd.FG_POOL, 5.0, tmpdir)
        dt = time.monotonic() - t0
    finally:
        socket.socket = real
    check(origin == "store" and len(lines) > 20, f"offline load from store origin={origin} lines={len(lines)} {dt*1000:.1f}ms")
    script = str(TOOLS / "lyricsStore.py")
    r = subprocess.run(["unshare", "-rn", sys.executable, script, "lookup", "--dir", tmpdir, "--title", "Umbrella",
                        "--artist", "Rihanna", "--duration-ms", "275986"], capture_output=True, text=True, timeout=20)
    check('"found":true' in r.stdout, "lookup inside a network namespace with no network (unshare -rn)")
    print("== retry bypasses the saved copy ==")
    lines, origin = sd.get_lyrics_for_track("", "Umbrella", ["Rihanna"], "", 275986, True, sd.FG_POOL, 5.0, tmpdir)
    check(origin == "online", f"bypass_cache=True refetched online (origin={origin})")


def test_pool_priority(tmpdir):
    print("== foreground not starved by prefetch ==")
    bg = [threading.Thread(target=sd.get_lyrics_for_track,
                           args=("", f"Nonexistent Song {i}", ["Nobody"], "", 200000, True, sd.BG_POOL, 8.0, ""))
          for i in range(3)]
    for t in bg:
        t.start()
    time.sleep(0.1)
    t0 = time.monotonic()
    lines, _ = sd.get_lyrics_for_track("", "Blinding Lights", ["The Weeknd"], "After Hours", 200040, True, sd.FG_POOL, 5.0, "")
    dt = time.monotonic() - t0
    check(bool(lines) and dt < 3.0, f"foreground fetch during prefetch flood took {dt:.2f}s")
    for t in bg:
        t.join()


def test_queue_prefetch(tmpdir):
    print("== queue prefetch ==")
    tok = sd.load_token(CLIENT_ID)
    if not tok:
        print("  SKIP (no Spotify token)")
        return
    code, st, _ = sd.spotify_api("GET", "/v1/me/player", tok, "")
    cur = (st or {}).get("item", {}).get("id", "") if code == 200 else ""
    code, q, _ = sd.spotify_api("GET", "/v1/me/player/queue", tok, "")
    queued = [x for x in (q or {}).get("queue") or [] if x.get("id") and x.get("id") != cur][:2]
    if not queued:
        print("  SKIP (empty queue)")
        return
    t0 = time.monotonic()
    sd._prefetch_worker(tok, "", cur, set(), set(), threading.Lock(), tmpdir)
    dt = time.monotonic() - t0
    found = 0
    for it in queued:
        t, artists, album, dur = sd._track_meta(it)
        hit = store.lookup(tmpdir, t, artists[0] if artists else "", artists, it["id"], dur)
        print(f"  {t[:40]:40} saved={bool(hit)}")
        found += bool(hit)
    check(found >= 1, f"prefetched {found}/{len(queued)} queued tracks into the store in {dt:.2f}s")


def playerctl(*args):
    return subprocess.run(["playerctl", "-p", "spotifast", *args], capture_output=True, text=True).stdout.strip()


def test_player():
    print("== play/pause ==")
    before = playerctl("status")
    if before not in ("Playing", "Paused"):
        print("  SKIP (spotifast not running)")
        return
    tok = sd.load_token(CLIENT_ID)
    try:
        # 1. Web API path, as spotifyDirect.py runs it
        if tok:
            code, st, _ = sd.spotify_api("GET", "/v1/me/player", tok, "")
            ctx = {"is_playing": bool((st or {}).get("is_playing")),
                   "device_id": ((st or {}).get("device") or {}).get("id", ""),
                   "disallows": ((st or {}).get("actions") or {}).get("disallows") or {}}
            res = sd.exec_player_cmd("play-pause", 0, tok, "", ctx)
            print(f"  Web API play-pause -> {res} (device {((st or {}).get('device') or {}).get('name')})")
            check(isinstance(res, dict) and "ok" in res, "Web API command reports a result instead of failing silently")
            time.sleep(1.2)
            if res.get("ok"):
                res2 = sd.exec_player_cmd("play-pause", 0, tok, "", ctx)
                print(f"  Web API play-pause (restore) -> {res2}")
                time.sleep(1.2)
        # 2. Local MPRIS path the widget uses for a local Spotify client / on cmd_failed
        s0 = playerctl("status")
        subprocess.run(["playerctl", "-p", "spotifast", "play-pause"], timeout=5)
        time.sleep(1.0)
        s1 = playerctl("status")
        check(s1 != s0, f"playerctl -p spotifast play-pause toggled {s0} -> {s1}")
        subprocess.run(["playerctl", "-p", "spotifast", "play-pause"], timeout=5)
        time.sleep(1.0)
    finally:
        if playerctl("status") != before:
            subprocess.run(["playerctl", "-p", "spotifast", "play" if before == "Playing" else "pause"], timeout=5)
            time.sleep(1.0)
        after = playerctl("status")
        print(f"  restored state: {before} -> {after}")
        check(after == before, "player state restored")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        d = str(Path(tmp) / "lyrics")
        test_fetch_quality(d)
        test_store_first_offline(d)
        test_pool_priority(d)
        test_queue_prefetch(d)
        if "--player" in sys.argv:
            test_player()
    print(f"\n{'ALL PASSED' if not FAILS else str(len(FAILS)) + ' FAILED'}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
