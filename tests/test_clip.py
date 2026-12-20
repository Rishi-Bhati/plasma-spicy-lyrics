#!/usr/bin/env python3
"""Unit tests for clipRecord.py, KRunner lyricsearch metadata/scanner, and setup-karaoke.sh.

Run: python3 -m unittest tests/test_clip.py -v
"""
import json
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = ROOT / "package/contents/ui/tools"
RUNNER_DIR = ROOT / "runner/com.local.spicylyrics.lyricsearch"
SETUP_SCRIPT = ROOT / "scripts/setup-karaoke.sh"

sys.path.insert(0, str(TOOLS_DIR))
sys.path.insert(0, str(RUNNER_DIR))

import clipRecord  # noqa: E402
import spicylyrics_runner  # noqa: E402


def _write_tiny_png(path: Path, width: int = 4, height: int = 4) -> None:
    """Write a valid minimal RGB PNG using stdlib only."""
    raw_rows = b"".join(b"\x00" + (b"\x10\x20\x30" * width) for _ in range(height))

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw_rows))
        + chunk(b"IEND", b"")
    )
    path.write_bytes(png)


class ClipRecordTests(unittest.TestCase):
    def test_sanitize_title(self):
        self.assertEqual(clipRecord.sanitize_title(""), "SpicyLyrics")
        self.assertEqual(clipRecord.sanitize_title("///..."), "SpicyLyrics")
        self.assertEqual(
            clipRecord.sanitize_title('AC/DC: Back *In* "Black"?'),
            "AC DC Back In Black",
        )
        long_title = "A" * 120
        self.assertLessEqual(len(clipRecord.sanitize_title(long_title)), clipRecord.MAX_TITLE_CHARS)

    def test_build_output_path(self):
        out = clipRecord.build_output_path(
            "Mr. Brightside / Live",
            output_dir=Path("/tmp/videos"),
            timestamp="20261221-001500",
        )
        self.assertEqual(out, Path("/tmp/videos/Mr. Brightside Live-20261221-001500.mp4"))
        default_out = clipRecord.build_output_path("Test", timestamp="20261221-001500")
        self.assertEqual(
            default_out,
            Path.home() / "Videos" / "SpicyLyrics" / "Test-20261221-001500.mp4",
        )

    def test_build_parec_argv(self):
        argv = clipRecord.build_parec_argv()
        self.assertEqual(
            argv,
            [
                "parec",
                "-d",
                "@DEFAULT_MONITOR@",
                "--raw",
                "--rate=48000",
                "--channels=2",
                "--format=s16le",
            ],
        )

    def test_build_ffmpeg_argv_with_offset_and_audio(self):
        argv = clipRecord.build_ffmpeg_argv(
            "/tmp/clip/frame_%06d.png",
            Path("/tmp/clip/audio.s16le"),
            Path("/tmp/out.mp4"),
            fps=12.5,
            out_fps=15.0,
            itsoffset=0.125,
            start_number=0,
            frame_count=180,
        )
        self.assertEqual(argv[0], "ffmpeg")
        self.assertIn("libx264", argv)
        self.assertIn("aac", argv)
        self.assertIn("-shortest", argv)
        self.assertIn("+faststart", argv)
        # -itsoffset must precede the video -i input so it shifts video, not audio.
        itsoff_idx = argv.index("-itsoffset")
        self.assertEqual(argv[itsoff_idx + 1], "0.125")
        video_i_idx = argv.index("/tmp/clip/frame_%06d.png")
        audio_i_idx = argv.index("/tmp/clip/audio.s16le")
        self.assertGreater(itsoff_idx, audio_i_idx)
        self.assertLess(itsoff_idx, video_i_idx)
        self.assertIn("scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p", argv)

    def test_build_ffmpeg_argv_no_offset_no_audio(self):
        argv = clipRecord.build_ffmpeg_argv(
            "/tmp/clip/frame_%06d.png",
            None,
            Path("/tmp/out.mp4"),
            itsoffset=0.0,
        )
        self.assertNotIn("-itsoffset", argv)
        self.assertNotIn("aac", argv)
        self.assertNotIn("-shortest", argv)

    def test_build_wl_copy_argv(self):
        self.assertEqual(clipRecord.build_wl_copy_argv(), ["wl-copy", "-t", "text/uri-list"])

    def test_compute_timing(self):
        off, fps = clipRecord.compute_timing(10.0, 10.15, 20.15, 151, target_fps=15.0)
        self.assertAlmostEqual(off, 0.15, places=3)
        self.assertAlmostEqual(fps, 15.0, places=2)

        off2, fps2 = clipRecord.compute_timing(10.0, 10.2, 20.2, 81, target_fps=15.0)
        self.assertAlmostEqual(off2, 0.2, places=3)
        self.assertAlmostEqual(fps2, 8.0, places=2)

        off0, fps0 = clipRecord.compute_timing(10.0, None, None, 0, target_fps=15.0)
        self.assertEqual((off0, fps0), (0.0, 15.0))

    @unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg not installed")
    def test_ffmpeg_mux_smoke(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            for i in range(4):
                _write_tiny_png(d / f"frame_{i:06d}.png", width=16, height=16)
            out_mp4 = d / "clip.mp4"
            argv = clipRecord.build_ffmpeg_argv(
                str(d / "frame_%06d.png"),
                None,
                out_mp4,
                fps=15.0,
                out_fps=15.0,
                frame_count=4,
            )
            proc = subprocess.run(argv, capture_output=True, text=True, check=False)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertTrue(out_mp4.is_file() and out_mp4.stat().st_size > 0)


class KRunnerTests(unittest.TestCase):
    def test_metadata_json_valid(self):
        meta_path = RUNNER_DIR / "metadata.json"
        self.assertTrue(meta_path.is_file())
        data = json.loads(meta_path.read_text(encoding="utf-8"))
        kplugin = data.get("KPlugin", {})
        self.assertEqual(kplugin.get("Id"), "com.local.spicylyrics.lyricsearch")
        for key in ("Name", "Description", "Icon", "Version", "License", "EnabledByDefault"):
            self.assertIn(key, kplugin)
            self.assertTrue(kplugin[key] is not None)
        self.assertEqual(data.get("X-Plasma-API"), "DBus2")
        self.assertEqual(data.get("X-Plasma-DBusRunner-Service"), "com.local.spicylyrics.lyricsearch")
        self.assertEqual(data.get("X-Plasma-DBusRunner-Path"), "/runner")

    def test_desktop_and_service_present(self):
        desktop = (RUNNER_DIR / "com.local.spicylyrics.lyricsearch.desktop").read_text(encoding="utf-8")
        service = (RUNNER_DIR / "com.local.spicylyrics.lyricsearch.service").read_text(encoding="utf-8")
        self.assertIn("X-Plasma-API=DBus2", desktop)
        self.assertIn("X-Plasma-DBusRunner-Service=com.local.spicylyrics.lyricsearch", desktop)
        self.assertIn("Name=com.local.spicylyrics.lyricsearch", service)

    def test_scan_lyrics_cap_20_and_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sync = base / ".sync"
            sync.mkdir()

            # Create 25 matching tracks via .sync/*.json + .lrc and 10 extra .lrc-only tracks.
            for i in range(25):
                lrc_name = f"Artist {i} - Starlight {i}.lrc"
                (base / lrc_name).write_text(f"[ti:Starlight {i}]\n[ar:Artist {i}]\n", encoding="utf-8")
                (sync / f"hash{i:02d}.json").write_text(
                    json.dumps({
                        "title": f"Starlight {i}",
                        "artist": f"Artist {i}",
                        "album": f"Album {i}",
                        "lrcFile": lrc_name,
                        "lines": [{"time": 0, "line": "ignored"}],
                    }),
                    encoding="utf-8",
                )

            for i in range(10):
                (base / f"LrcOnly {i} - Starlight Extra {i}.lrc").write_text(
                    f"[ti:Starlight Extra {i}]\n[ar:LrcOnly {i}]\n",
                    encoding="utf-8",
                )

            # index.json and traversal attempt must be ignored safely.
            (sync / "index.json").write_text('{"artist|starlight":"hash00"}', encoding="utf-8")
            (sync / "evil.json").write_text(
                json.dumps({"title": "Starlight Evil", "artist": "X", "lrcFile": "../outside.lrc"}),
                encoding="utf-8",
            )

            matches = spicylyrics_runner.scan_lyrics("starlight", lyrics_dir=base)
            self.assertEqual(len(matches), 20)
            self.assertTrue(all("Starlight" in m["title"] for m in matches))

            # Prefix query works and deduplicates .sync + .lrc for the same file.
            exact = spicylyrics_runner.scan_lyrics("lyrics Starlight 0", lyrics_dir=base)
            paths = [m["lrc_path"] for m in exact]
            self.assertEqual(len(paths), len(set(paths)))
            self.assertEqual(exact[0]["title"], "Starlight 0")
            self.assertEqual(exact[0]["album"], "Album 0")

            # Short queries (<2 chars) return nothing.
            self.assertEqual(spicylyrics_runner.scan_lyrics("s", lyrics_dir=base), [])

            # Path traversal outside lyrics_dir is rejected on activation.
            ok, _ = spicylyrics_runner.activate_match(str(base.parent / "other.lrc"), lyrics_dir=base)
            self.assertFalse(ok)


class SetupScriptTests(unittest.TestCase):
    def test_setup_karaoke_script(self):
        self.assertTrue(SETUP_SCRIPT.is_file())
        proc = subprocess.run(["bash", "-n", str(SETUP_SCRIPT)], capture_output=True, text=True, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        text = SETUP_SCRIPT.read_text(encoding="utf-8")
        self.assertIn("set -euo pipefail", text)
        self.assertIn("https://download.pytorch.org/whl/cu128", text)
        self.assertIn("--no-deps demucs", text)
        for pkg in ("julius", "einops", "pyyaml", "openunmix", "numpy", "soundfile"):
            self.assertIn(pkg, text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
