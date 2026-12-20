"""Tests for package/contents/ui/tools/chordsFetch.py."""

from __future__ import annotations

import html
import json
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent.parent / "package" / "contents" / "ui" / "tools"
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import chordsFetch as cf  # noqa: E402


def _make_ug_page(page_data: dict) -> str:
    payload = {"store": {"page": {"data": page_data}}}
    encoded = html.escape(json.dumps(payload), quote=True)
    return f'<!doctype html><html><body><div class="js-store" data-content="{encoded}"></div></body></html>'


class TestTransposeChords(unittest.TestCase):
    def test_am_to_cm_plus_3(self) -> None:
        self.assertEqual(cf.transpose_chords("[Am]Hello", 3), "[Cm]Hello")

    def test_slash_bass_note(self) -> None:
        self.assertEqual(cf.transpose_chords("[C/G]Line [D/F#]end", 2), "[D/A]Line [E/G#]end")
        self.assertEqual(cf.transpose_chords("[C/G]", -1), "[B/F#]")

    def test_wrap_b_to_c_and_negative(self) -> None:
        self.assertEqual(cf.transpose_chords("[B] [Bm7] [B7sus4]", 1), "[C] [Cm7] [C7sus4]")
        self.assertEqual(cf.transpose_chords("[C] [Cm]", -1), "[B] [Bm]")
        self.assertEqual(cf.transpose_chords("[Am]", -2), "[Gm]")
        # -11 is equivalent to +1 mod 12
        self.assertEqual(cf.transpose_chords("[B]", -11), "[C]")
        self.assertEqual(cf.transpose_chords("[Am]", 12), "[Am]")
        self.assertEqual(cf.transpose_chords("[Am]", 0), "[Am]")

    def test_flats_and_sharps_preference(self) -> None:
        self.assertEqual(cf.transpose_chords("[Bb] [Eb/G]", 2), "[C] [F/A]")
        self.assertEqual(cf.transpose_chords("[C] [F]", 1), "[C#] [F#]")

    def test_preserves_sections_and_lyrics(self) -> None:
        sheet = "[Intro]\n[G] [D] [Em] [C]\n\n[Verse 1]\n[G]A bright [Am7]day in [Chorus] [Bridge]"
        out = cf.transpose_chords(sheet, 2)
        self.assertIn("[Intro]", out)
        self.assertIn("[Verse 1]", out)
        self.assertIn("[Chorus]", out)
        self.assertIn("[Bridge]", out)
        self.assertIn("[A] [E] [F#m] [D]", out)
        self.assertIn("[A]A bright [Bm7]day", out)


class TestSanitizeTitle(unittest.TestCase):
    def test_basic_and_unicode(self) -> None:
        self.assertEqual(cf.sanitize_title("Wonderwall (Remastered 2014)"), "wonderwall_remastered_2014")
        self.assertEqual(cf.sanitize_title("Café / Résumé!"), "cafe_resume")
        self.assertEqual(cf.sanitize_title("   "), "untitled")
        self.assertEqual(len(cf.sanitize_title("a" * 100, max_len=32)), 32)


class TestUgParsers(unittest.TestCase):
    def test_parse_search_fixture(self) -> None:
        page = _make_ug_page(
            {
                "results": [
                    {
                        "id": 999,
                        "song_name": "Wonderwall",
                        "artist_name": "Oasis",
                        "type": "Official",
                        "version": 1,
                        "rating": 4.9,
                        "votes": 5000,
                        "tab_url": "https://tabs.ultimate-guitar.com/tab/oasis/wonderwall-official-999",
                    },
                    {
                        "id": 6125,
                        "song_name": "Wonderwall",
                        "artist_name": "Oasis",
                        "type": "Chords",
                        "version": 1,
                        "difficulty": "intermediate",
                        "rating": 4.6,
                        "votes": 2500,
                        "tab_url": "https://tabs.ultimate-guitar.com/tab/oasis/wonderwall-chords-6125",
                    },
                    {
                        "id": 6126,
                        "song_name": "Wonderwall",
                        "artist_name": "Oasis",
                        "type": "Chords",
                        "version": 2,
                        "difficulty": "novice",
                        "rating": 4.8,
                        "votes": 4100,
                        "tab_url": "https://tabs.ultimate-guitar.com/tab/oasis/wonderwall-chords-6126",
                    },
                ]
            }
        )
        versions = cf.parse_ug_search_html(page, title="Wonderwall", artist="Oasis")
        self.assertEqual(len(versions), 2)
        # Higher rated / more votes version ranked first
        self.assertEqual(versions[0]["id"], "6126")
        self.assertIn("novice", versions[0]["label"])
        self.assertIn("v2", versions[0]["label"])
        self.assertEqual(versions[1]["id"], "6125")

    def test_parse_tab_fixture(self) -> None:
        wiki = (
            "[Intro]\r\n"
            "[ch]G[/ch]  [ch]D[/ch]  [ch]Em[/ch]  [ch]C[/ch]\r\n"
            "\r\n"
            "[Verse 1]\r\n"
            "[tab][ch]G[/ch]           [ch]D[/ch]\r\n"
            "Today is gonna be the day[/tab]\r\n"
            "[tab]          [ch]Em[/ch]             [ch]C/G[/ch]\r\n"
            "That they throw it back to you[/tab]\r\n"
        )
        page = _make_ug_page(
            {
                "tab": {
                    "id": 6125,
                    "song_name": "Wonderwall",
                    "artist_name": "Oasis",
                    "type": "Chords",
                    "version": 1,
                    "rating": 4.6,
                    "votes": 2500,
                    "difficulty": "intermediate",
                    "tab_url": "https://tabs.ultimate-guitar.com/tab/oasis/wonderwall-chords-6125",
                },
                "tab_view": {
                    "meta": {"capo": 2, "tonality": "F#m", "difficulty": "intermediate"},
                    "wiki_tab": {"content": wiki},
                },
            }
        )
        parsed = cf.parse_ug_tab_html(page)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["title"], "Wonderwall")
        self.assertEqual(parsed["capo"], 2)
        self.assertIn("Capo 2", parsed["version_label"])
        text = parsed["text"]
        self.assertIn("[Intro]", text)
        self.assertIn("[G] [D] [Em] [C]", text)
        self.assertIn("[Verse 1]", text)
        self.assertIn("[G]Today is gon[D]na be the day", text)
        self.assertIn("[Em]", text)
        self.assertIn("[C/G]", text)


class TestDiskCache(unittest.TestCase):
    def test_cache_round_trip_and_pruning(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cache_dir = Path(tmp)
            payload = {"ok": True, "title": "Alfaaz", "capo": 2, "text": "[G]Pata Ni Chala"}
            cf.cache_write(cache_dir, "Alfaaz", "Hamza Malik", "6660815", payload)
            loaded = cf.cache_read(cache_dir, "Alfaaz", "Hamza Malik", "6660815")
            self.assertEqual(loaded, payload)
            self.assertIsNone(cf.cache_read(cache_dir, "Alfaaz", "Hamza Malik", "other_id"))

            # Verify pruning keeps cache bounded
            for i in range(6):
                cf.cache_write(cache_dir, f"Song {i}", "Artist", str(i), {"ok": True, "text": "x"})
            cf._prune_cache(cache_dir, max_files=3)
            remaining = list(cache_dir.glob("*.json"))
            self.assertLessEqual(len(remaining), 3)


if __name__ == "__main__":
    unittest.main()
