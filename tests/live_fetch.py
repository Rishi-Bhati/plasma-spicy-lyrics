#!/usr/bin/env python3
"""Live check of the lyric search: asks the real sources for a few songs. Uses the network, so it
is not part of the unit tests.

    python3 tests/live_fetch.py
"""
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "package" / "contents" / "ui" / "tools"))
import lyricsFetch as fetch  # noqa: E402
import lyricsStore as store  # noqa: E402

SONGS = [
    fetch.Song('City Of Stars - From "La La Land" Soundtrack', ["Ryan Gosling", "Emma Stone"], "La La Land", 149706),
    fetch.Song("Bohemian Rhapsody - Remastered 2011", ["Queen"], "A Night At The Opera", 354320),
    fetch.Song("Blinding Lights", ["The Weeknd"], "After Hours", 200040),
    fetch.Song("Peaches (feat. Daniel Caesar & Giveon)", ["Justin Bieber", "Daniel Caesar", "Giveon"], "Justice", 198082),
    fetch.Song("Tum Hi Ho", ["Mithoon", "Arijit Singh"], "Aashiqui 2", 262000),
]


def main():
    failed = 0
    with tempfile.TemporaryDirectory() as tmp:
        for song in SONGS:
            t0, shown, got = time.monotonic(), [], []

            def emit(msg):
                shown.append(time.monotonic() - t0)
                got.append(msg)
            fetch.get_lyrics(song, emit, tmp, offsets_file=tmp + "/offsets.json")
            q = store.quality(got[-1].get("lines") or [], song.dur_ms)
            ok = got[-1]["status"] == "found" and q["lines"] >= 12 and q["coverage"] >= 0.6
            failed += not ok
            print(f"{'ok  ' if ok else 'FAIL'} {song.title[:40]:40} {got[-1].get('provider', ''):14} "
                  f"first {shown[0]:.2f}s  done {shown[-1]:.2f}s  {q}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
