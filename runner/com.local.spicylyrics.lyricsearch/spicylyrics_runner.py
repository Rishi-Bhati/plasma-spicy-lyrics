#!/usr/bin/env python3
"""Plasma 6 KRunner DBus2 runner for locally saved Spicy Lyrics.

Scans ~/.local/share/plasma-spicy-lyrics/lyrics/*.lrc and .sync/*.json for
title/artist substring matches (capped at 20 results, strictly offline / zero
network calls). Activating a result opens the .lrc file via xdg-open; a
secondary KRunner action copies the .lrc path to the clipboard.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Optional

DEFAULT_LYRICS_DIR = Path("~/.local/share/plasma-spicy-lyrics/lyrics")
MAX_RESULTS = 20
LRC_HEADER_BYTES = 1024
BUS_NAME = "com.local.spicylyrics.lyricsearch"
OBJ_PATH = "/runner"
IFACE_NAME = "org.kde.krunner1"

_TAG_RE = re.compile(r"^\[(ti|ar|al):([^\]]*)\]\s*$", re.IGNORECASE)


def default_lyrics_dir() -> Path:
    return DEFAULT_LYRICS_DIR.expanduser()


def normalize_query(query: str) -> str:
    q = (query or "").strip()
    if q.lower().startswith("lyrics "):
        q = q[7:].strip()
    return q


def score_match(needle: str, title: str, artist: str) -> float:
    """Return relevance in [0.0, 1.0] for substring match, or 0.0 if no match."""
    n = needle.lower()
    if not n:
        return 0.0
    t = (title or "").lower()
    a = (artist or "").lower()
    combined = f"{a} - {t}".strip(" -")
    if n == t or n == a or n == combined:
        return 1.0
    if t.startswith(n) or a.startswith(n):
        return 0.9
    if n in t:
        return 0.8
    if n in a:
        return 0.75
    if n in combined:
        return 0.7
    return 0.0


def _insert_bounded(results: list[dict], item: dict, limit: int) -> None:
    """Insert or update item keeping results strictly bounded to <= limit entries."""
    for existing in results:
        if existing["lrc_path"] == item["lrc_path"]:
            if item["relevance"] > existing["relevance"]:
                existing.update(item)
            return

    if len(results) < limit:
        results.append(item)
        return

    # Evict the lowest-ranked item only if the new item beats it.
    worst_idx = min(
        range(len(results)),
        key=lambda i: (results[i]["relevance"], results[i]["title"].lower()),
    )
    if item["relevance"] > results[worst_idx]["relevance"]:
        results[worst_idx] = item


def _parse_lrc_header(lrc_path: Path) -> tuple[str, str, str]:
    """Read only the first LRC_HEADER_BYTES to extract [ti:], [ar:], [al:] metadata."""
    title = ""
    artist = ""
    album = ""
    try:
        with open(lrc_path, "r", encoding="utf-8", errors="replace") as fh:
            head = fh.read(LRC_HEADER_BYTES)
    except OSError:
        head = ""

    for line in head.splitlines()[:16]:
        m = _TAG_RE.match(line.strip())
        if not m:
            continue
        key, val = m.group(1).lower(), m.group(2).strip()
        if key == "ti" and not title:
            title = val
        elif key == "ar" and not artist:
            artist = val
        elif key == "al" and not album:
            album = val

    if not title or not artist:
        stem = lrc_path.stem
        if " - " in stem:
            a_part, t_part = stem.split(" - ", 1)
            artist = artist or a_part.strip()
            title = title or t_part.strip()
        else:
            title = title or stem
    return title, artist, album


def scan_lyrics(
    query: str,
    lyrics_dir: Optional[Path] = None,
    limit: int = MAX_RESULTS,
) -> list[dict]:
    """Scan .sync/*.json and *.lrc locally for matching tracks, capped at limit."""
    needle = normalize_query(query)
    if len(needle) < 2 or limit <= 0:
        return []

    base = (lyrics_dir if lyrics_dir is not None else default_lyrics_dir()).expanduser()
    if not base.is_dir():
        return []
    base_resolved = base.resolve()

    results: list[dict] = []

    # 1. Scan .sync/*.json metadata one file at a time (discard lyric lines immediately).
    sync_dir = base / ".sync"
    if sync_dir.is_dir():
        try:
            with os.scandir(sync_dir) as it:
                for entry in it:
                    if not entry.is_file() or not entry.name.endswith(".json"):
                        continue
                    if entry.name == "index.json":
                        continue
                    try:
                        with open(entry.path, "r", encoding="utf-8") as fh:
                            data = json.load(fh)
                    except (OSError, ValueError):
                        continue
                    if not isinstance(data, dict):
                        continue
                    title = str(data.get("title") or "").strip()
                    artist = str(data.get("artist") or "").strip()
                    if not artist and isinstance(data.get("artists"), list):
                        artist = ", ".join(str(a) for a in data["artists"] if a)
                    album = str(data.get("album") or "").strip()
                    lrc_rel = str(data.get("lrcFile") or "").strip()
                    # Drop the parsed dict right away so lyric lines never accumulate in RAM.
                    del data

                    if not lrc_rel:
                        continue
                    lrc_path = (base / lrc_rel).resolve()
                    if not lrc_path.is_relative_to(base_resolved) or not lrc_path.is_file():
                        continue

                    rel = score_match(needle, title, artist)
                    if rel <= 0.0:
                        continue

                    _insert_bounded(
                        results,
                        {
                            "id": str(lrc_path),
                            "title": title or lrc_path.stem,
                            "artist": artist,
                            "album": album,
                            "lrc_path": str(lrc_path),
                            "relevance": rel,
                        },
                        limit,
                    )
        except OSError:
            pass

    # 2. Scan *.lrc headers for tracks without .sync metadata or higher-scoring direct files.
    try:
        with os.scandir(base) as it:
            for entry in it:
                if not entry.is_file() or not entry.name.lower().endswith(".lrc"):
                    continue
                lrc_path = Path(entry.path).resolve()
                if not lrc_path.is_relative_to(base_resolved):
                    continue
                title, artist, album = _parse_lrc_header(lrc_path)
                rel = score_match(needle, title, artist)
                if rel <= 0.0:
                    continue
                _insert_bounded(
                    results,
                    {
                        "id": str(lrc_path),
                        "title": title,
                        "artist": artist,
                        "album": album,
                        "lrc_path": str(lrc_path),
                        "relevance": rel,
                    },
                    limit,
                )
    except OSError:
        pass

    results.sort(key=lambda r: (-r["relevance"], r["title"].lower(), r["artist"].lower()))
    return results[:limit]


def _copy_text(text: str) -> bool:
    for argv in (
        ["wl-copy"],
        ["xclip", "-selection", "clipboard"],
        ["xsel", "--clipboard", "--input"],
    ):
        if shutil.which(argv[0]):
            try:
                res = subprocess.run(
                    argv,
                    input=text.encode("utf-8"),
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=2.0,
                    check=False,
                )
                if res.returncode == 0:
                    return True
            except (OSError, subprocess.TimeoutExpired):
                continue
    return False


def activate_match(
    match_id: str,
    action_id: str = "",
    lyrics_dir: Optional[Path] = None,
) -> tuple[bool, str]:
    """Activate a match: xdg-open the .lrc file, or copy its path for action 'copy'."""
    if not match_id:
        return False, "empty match id"

    base = (lyrics_dir if lyrics_dir is not None else default_lyrics_dir()).expanduser().resolve()
    target = Path(match_id).expanduser().resolve()
    if not target.is_relative_to(base) or target.suffix.lower() != ".lrc" or not target.is_file():
        return False, "invalid lyric file"

    if action_id == "copy":
        ok = _copy_text(str(target))
        return ok, "copied" if ok else "clipboard tool unavailable"

    if shutil.which("xdg-open"):
        try:
            subprocess.Popen(
                ["xdg-open", str(target)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return True, "opened"
        except OSError:
            pass

    ok = _copy_text(str(target))
    return ok, "copied" if ok else "xdg-open unavailable"


def run_dbus_service() -> int:
    import dbus
    import dbus.mainloop.glib
    import dbus.service
    from gi.repository import GLib

    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)

    class SpicyLyricsRunner(dbus.service.Object):
        def __init__(self, bus_name):
            super().__init__(bus_name, OBJ_PATH)
            self._activation_token = ""

        @dbus.service.method(IFACE_NAME, in_signature="s", out_signature="")
        def SetActivationToken(self, token):
            self._activation_token = str(token or "")

        @dbus.service.method(IFACE_NAME, in_signature="", out_signature="")
        def Teardown(self):
            self._activation_token = ""

        @dbus.service.method(IFACE_NAME, in_signature="", out_signature="a{sv}")
        def Config(self):
            return {
                "MinLetterCount": dbus.Int32(2),
                "TriggerWords": dbus.Array(["lyrics"], signature="s"),
            }

        @dbus.service.method(IFACE_NAME, in_signature="", out_signature="a(sss)")
        def Actions(self):
            return [
                ("copy", "Copy .lrc path", "edit-copy"),
            ]

        @dbus.service.method(IFACE_NAME, in_signature="s", out_signature="a(sssida{sv})")
        def Match(self, query):
            items = scan_lyrics(str(query or ""), limit=MAX_RESULTS)
            out = []
            for item in items:
                label = f"{item['artist']} — {item['title']}" if item["artist"] else item["title"]
                subtext = item["album"] if item["album"] else item["lrc_path"]
                cat_rel = 70 if item["relevance"] >= 0.9 else 50
                props = {
                    "subtext": dbus.String(subtext),
                    "category": dbus.String("Spicy Lyrics"),
                    "urls": dbus.Array([Path(item["lrc_path"]).as_uri()], signature="s"),
                    "actions": dbus.Array(["copy"], signature="s"),
                }
                out.append((
                    dbus.String(item["id"]),
                    dbus.String(label),
                    dbus.String("view-media-lyrics"),
                    dbus.Int32(cat_rel),
                    dbus.Double(item["relevance"]),
                    props,
                ))
            return out

        @dbus.service.method(IFACE_NAME, in_signature="ss", out_signature="")
        def Run(self, match_id, action_id):
            if self._activation_token:
                os.environ["XDG_ACTIVATION_TOKEN"] = self._activation_token
                self._activation_token = ""
            activate_match(str(match_id or ""), str(action_id or ""))

    session_bus = dbus.SessionBus()
    bus_name = dbus.service.BusName(BUS_NAME, session_bus)
    SpicyLyricsRunner(bus_name)
    GLib.MainLoop().run()
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="Spicy Lyrics KRunner DBus2 service")
    ap.add_argument("--query", default=None, help="Run a one-shot offline query and print JSON")
    ap.add_argument("--dir", default=None, help="Override lyrics directory")
    args = ap.parse_args(argv)

    if args.query is not None:
        lyrics_dir = Path(args.dir).expanduser() if args.dir else None
        print(json.dumps(scan_lyrics(args.query, lyrics_dir=lyrics_dir), indent=2))
        return 0

    return run_dbus_service()


if __name__ == "__main__":
    sys.exit(main())
