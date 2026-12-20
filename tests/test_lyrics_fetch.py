#!/usr/bin/env python3
"""Offline unit tests for lyricsFetch.py (choosing between sources) and spotifyDirect.py.

Run:  python3 -m unittest discover -s tests -v
"""
import json
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "package" / "contents" / "ui" / "tools")]
import lyricsFetch as fetch  # noqa: E402
import lyricsStore as store  # noqa: E402
import spotifyDirect as sd  # noqa: E402
from test_bridge import Widget  # noqa: E402

NS = 1_000_000
DUR = 180000


def lyrics(words, shift_ms=0, synced=False, n=24):
    """n lines made of `words`, one every 7 s."""
    out = []
    for i in range(n):
        t = 3000 + i * 7000 + shift_ms
        text = " ".join(words[(i * 3 + k) % len(words)] for k in range(5))
        line = {"time": t * NS, "line": text}
        if synced:
            line["words"] = [{"start": (t + k * 400) * NS, "end": (t + k * 400 + 350) * NS, "word": w}
                             for k, w in enumerate(text.split())]
        out.append(line)
    return out


RIGHT = "midnight river running over stones while lanterns drift along the quiet harbor wall tonight".split()
WRONG = "summer engine shouting loud across an empty parking lot beneath electric yellow signs forever".split()


def provider(name, lines, title="Song", artist="Artist", dur=DUR, wait=0.0):
    def ask(song):
        time.sleep(wait)
        c = fetch._candidate(song, name, lines, title, artist, dur)
        return [c] if c else []
    return ask


def down(_song):
    raise fetch.NetError("no answer")


class VocalsTests(unittest.TestCase):
    TTML = ('<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head><metadata>'
            '<ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/>'
            '<ttm:agent type="group" xml:id="v1000"/></metadata></head><body><div>'
            '<p begin="1.0" end="3.0" ttm:agent="v1"><span begin="1.0" end="1.5">I</span> '
            '<span begin="1.5" end="2.0">need</span> <span begin="2.0" end="2.5">you</span> '
            '<span ttm:role="x-bg"><span begin="2.2" end="2.6">(You)</span></span></p>'
            '<p begin="4.0" end="5.0" ttm:agent="v2"><span begin="4.0" end="5.0">Hey</span></p>'
            '<p begin="6.0" end="7.0" ttm:agent="v1000"><span begin="6.0" end="7.0">Both</span></p>'
            '</div></body></tt>')

    def test_ttml_background_vocals_and_duet(self):
        lines = fetch.parse_ttml(self.TTML)
        self.assertEqual(lines[1]["line"], "I need you")
        self.assertEqual("".join(w["word"] for w in lines[1]["bg"]), "(You)")
        self.assertFalse(lines[1].get("opposite"))
        self.assertTrue(lines[2].get("opposite"))   # the second singer sits on the right
        self.assertFalse(lines[3].get("opposite"))  # group lines stay left

    def test_ttml_translation_and_roman_preserved(self):
        ttml = self.TTML.replace(
            '<span ttm:role="x-bg"><span begin="2.2" end="2.6">(You)</span></span>',
            '<span ttm:role="x-roman"><span begin="1.0" end="2.5">ai niisu yuu</span></span>'
            '<span ttm:role="x-translation"><span begin="1.0" end="2.5">I want you</span></span>'
            '<span ttm:role="x-bg"><span begin="2.2" end="2.6">(You)</span></span>')
        lines = fetch.parse_ttml(ttml)
        self.assertEqual(lines[1]["line"], "I need you")
        self.assertEqual(lines[1].get("roman"), "ai niisu yuu")
        self.assertEqual(lines[1].get("translation"), "I want you")
        self.assertNotIn("roman", lines[2])

    def test_lyricsplus_background_vocals(self):
        data = {"type": "Word", "metadata": {"agents": {"v1": {"type": "person", "alias": "v1"}}}, "lyrics": [
            {"time": 1000, "text": "Back to you (back)", "element": {"singer": "v1"}, "syllabus": [
                {"time": 1000, "duration": 300, "text": "Back "}, {"time": 1300, "duration": 300, "text": "to "},
                {"time": 1600, "duration": 300, "text": "you "},
                {"time": 1800, "duration": 400, "text": "(back)", "isBackground": True}]}]}
        lines = fetch.parse_kpoe(data)
        self.assertEqual(lines[1]["line"], "Back to you")
        self.assertEqual([w["word"] for w in lines[1]["bg"]], ["(back)"])
        self.assertFalse(lines[1].get("opposite"))  # one singer: no duet


class Base(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = tmp.name + "/lyrics"
        self.health = fetch.Health(tmp.name + "/providers.json")
        self.offsets = tmp.name + "/offsets.json"
        self.song = fetch.Song("Song", ["Artist"], "Album", DUR)

    def get(self, providers, song=None, **kw):
        got = []
        fetch.get_lyrics(song or self.song, got.append, self.dir, providers=providers, health=self.health,
                         offsets_file=self.offsets, **kw)
        self.assertEqual([m["final"] for m in got], [False] * (len(got) - 1) + [True])
        return got


class ChoosingTests(Base):
    def test_majority_beats_wrong_lyrics(self):
        got = self.get({"a": provider("a", lyrics(WRONG, synced=True)), "b": provider("b", lyrics(RIGHT)),
                        "c": provider("c", lyrics(RIGHT, 150))})
        self.assertEqual(got[-1]["lines"][0]["line"], lyrics(RIGHT)[0]["line"])

    def test_other_song_or_length_is_never_taken(self):
        for bad in (provider("a", lyrics(WRONG), title="Something Else"), provider("a", lyrics(WRONG), artist="Nobody"),
                    provider("a", lyrics(WRONG), dur=DUR + 60000)):
            self.assertEqual(self.get({"a": bad})[-1]["status"], "missing")

    def test_word_sync_replaces_line_sync(self):
        got = self.get({"a": provider("a", lyrics(RIGHT)), "b": provider("b", lyrics(RIGHT, synced=True), wait=0.5)})
        self.assertTrue(store.quality(got[-1]["lines"], DUR)["wordSync"] > 0.9)

    def test_fast_answer_does_not_wait_for_slow_sources(self):
        first = []
        t0 = time.monotonic()
        fetch.find_lyrics(self.song, lambda r: first.append(time.monotonic() - t0), health=self.health,
                          providers={"a": provider("a", lyrics(RIGHT)), "b": provider("b", lyrics(RIGHT)),
                                     "slow": provider("slow", lyrics(RIGHT), wait=3)})
        self.assertLess(first[0], 1.3)  # (line by line only: a moment is left for word sync)

    def test_offline_is_not_missing(self):
        self.assertEqual(self.get({"a": down, "b": down})[-1]["status"], "offline")
        self.assertEqual(self.get({"a": down, "b": lambda s: []})[-1]["status"], "missing")

    def test_dead_sources_are_skipped(self):
        for _ in range(2):
            self.get({"a": down, "b": lambda s: []})
        self.assertTrue(self.health.skipped("a"))
        self.assertFalse(self.health.skipped("b"))


class SavedTests(Base):
    def test_saved_and_found_again_without_network(self):
        self.get({"a": provider("a", lyrics(RIGHT)), "b": provider("b", lyrics(RIGHT))})
        got = self.get({"a": down})
        self.assertEqual((got[-1]["status"], got[-1]["origin"]), ("found", "store"))

    def test_retry_takes_another_source(self):
        ps = {"a": provider("a", lyrics(RIGHT, synced=True)), "b": provider("b", lyrics(RIGHT))}
        one = self.get(ps)[-1]["provider"]
        two = self.get(ps, force=True, skip=[one])[-1]["provider"]
        self.assertNotEqual(one, two)
        self.assertEqual(self.get(ps, force=True, skip=["a", "b"])[-1]["status"], "found")  # from the start again

    def test_wrong_saved_copy_is_replaced(self):
        # Saved by an older version, which did not compare sources
        store.save(self.dir, lyrics(WRONG), "Song", "Artist", duration_ms=DUR)
        got = self.get({"a": provider("a", lyrics(RIGHT)), "b": provider("b", lyrics(RIGHT))})
        self.assertEqual(got[0]["origin"], "store")  # shown at once
        self.assertEqual(got[-1]["lines"][0]["line"], lyrics(RIGHT)[0]["line"])

    def test_manual_timing_follows_replaced_lyrics(self):
        store.save(self.dir, lyrics(RIGHT, 4000), "Song", "Artist", duration_ms=DUR)
        store.set_offset("Artist", "Song", 4000, self.offsets)
        got = self.get({"a": provider("a", lyrics(RIGHT, synced=True)), "b": provider("b", lyrics(RIGHT))})
        self.assertEqual(got[-1]["origin"], "online")
        self.assertLess(abs(got[-1]["offsetMs"]), 150)

    def test_lrc_next_to_the_music(self):
        path = Path(self.dir).parent / "a track.flac"
        path.with_suffix(".lrc").write_text("[00:01.00]mine\n[00:03.00]own\n")
        song = fetch.Song("Song", ["Artist"], "", DUR, path.as_uri())
        self.assertEqual(self.get({"a": down}, song)[-1]["lines"][-1]["line"], "own")


class SpotifyDirectTests(Base):
    """run_bridge() against a pretend Web API."""

    def setUp(self):
        super().setUp()
        self.state = {"is_playing": True, "progress_ms": 5000, "currently_playing_type": "track",
                      "device": {"id": "d", "name": "Phone"}, "actions": {},
                      "item": self.track("1" * 22, "Song")}
        self.calls = []
        for target, name, new in ((sd, "spotify_api", self.api), (sd, "load_token", lambda cid: {"access_token": "x"}),
                                  (fetch, "PROVIDERS", {"a": provider("a", lyrics(RIGHT)), "b": provider("b", lyrics(RIGHT))}),
                                  (fetch, "Health", lambda: self.health)):
            p = mock.patch.object(target, name, new)
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(setattr, sd, "g_stop", False)

    @staticmethod
    def track(tid, title):
        return {"id": tid, "name": title, "type": "track", "artists": [{"name": "Artist"}], "duration_ms": DUR,
                "album": {"name": "Album", "images": []}, "uri": "spotify:track:" + tid}

    def api(self, method, path, *_a, **_k):
        self.calls.append((method, path))
        if path.startswith("/v1/me/player/queue"):
            return 200, {"queue": [self.track("2" * 22, "Song")]}, {}
        if path.startswith("/v1/me/player/pause"):
            self.state["is_playing"] = False
            return 204, None, {}
        if path.startswith("/v1/me/player/play"):
            return 403, None, {}
        return 200, json.loads(json.dumps(self.state)), {}

    def test_bridge(self):
        def start(url):
            threading.Thread(target=lambda: self.run_quietly(url), daemon=True).start()
        w = Widget(start)
        try:
            self.assertEqual(w.wait(lambda m: m["type"] == "hello")["key"], "secret")
            m = w.wait(lambda m: m["type"] == "spotify_tick" and m.get("lines"), timeout=3)
            self.assertEqual((m["info"]["title"], m["info"]["status"], m["alt"]), ("Song", "Playing", "lyric"))
            w.send(type="cmd", action="pause")
            self.assertTrue(w.wait(lambda m: m["type"] == "cmd_result")["ok"])
            w.wait(lambda m: m["type"] == "spotify_tick" and m["id"] and m["info"]["status"] == "Paused")
            n = len(w.msgs)
            w.send(type="cmd", action="play")
            self.assertFalse(w.wait(lambda m: m["type"] == "cmd_result", since=n)["ok"])
            n = len(w.msgs)
            w.send(type="cmd", action="retry")
            # Retry on the saved copy fetches it fresh (from every source) instead of the store
            again = w.wait(lambda m: m["type"] == "spotify_tick" and m.get("lines") and not m["busy"]
                           and not m["fromStore"], since=n, timeout=8)
            self.assertNotEqual(again["provider"], "")
            w.send(type="cmd", action="standby")
            time.sleep(1)
            before = len(self.calls)
            time.sleep(2)
            self.assertLessEqual(len(self.calls) - before, 1)
        finally:
            sd.g_stop = True
            w.close()
            time.sleep(0.2)

    @staticmethod
    def run_quietly(url):
        try:
            sd.run_bridge(url, "cid", "", "")
        except (OSError, ConnectionError):
            pass


if __name__ == "__main__":
    unittest.main(verbosity=2)
