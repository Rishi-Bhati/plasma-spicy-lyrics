#!/usr/bin/env python3
"""Fetch, parse, cache, and transpose guitar chord sheets (stdlib-only CLI).

Primary source: Ultimate Guitar (https://www.ultimate-guitar.com)
  - Search endpoint: https://www.ultimate-guitar.com/search.php?search_type=title&value=<query>
  - Tab endpoint:    https://tabs.ultimate-guitar.com/tab/...
  - Both return server-rendered HTML with an embedded JSON payload in
    `<div class="js-store" data-content="...">`.
  - Chord sheets use `[ch]Chord[/ch]` and `[tab]...[/tab]` markup alongside
    `[Section]` headers, which this module normalizes into inline `[Chord]`
    notation (`[G]Lyrics [D]here`).

Modes:
  chordsFetch.py search --title TITLE [--artist ARTIST] [--cache-dir DIR] [--no-cache]
  chordsFetch.py fetch  --url URL [--id ID] [--title TITLE] [--artist ARTIST] [--cache-dir DIR] [--no-cache]
"""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

USER_AGENT = (
    "plasma-spicy-lyrics/1.0 "
    "(https://github.com/rishi/plasma-spicy-lyrics; guitar-chords) "
    "Mozilla/5.0"
)
HTTP_TIMEOUT_S = 10
MAX_RESPONSE_BYTES = 256 * 1024  # 256 KB hard cap on fetched bytes
MAX_TEXT_CHARS = 64 * 1024       # 64 KB cap on normalized chord sheet text
MAX_CACHE_FILES = 120
DEFAULT_CACHE_DIR = Path.home() / ".local" / "share" / "plasma-spicy-lyrics" / "chords"

# Chromatic scale with sharps preference
NOTES_SHARP = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
NOTE_TO_SEMITONE = {
    "C": 0, "B#": 0,
    "C#": 1, "Db": 1,
    "D": 2,
    "D#": 3, "Eb": 3,
    "E": 4, "Fb": 4,
    "F": 5, "E#": 5,
    "F#": 6, "Gb": 6,
    "G": 7,
    "G#": 8, "Ab": 8,
    "A": 9,
    "A#": 10, "Bb": 10,
    "B": 11, "Cb": 11,
}

# Matches a single chord token (without brackets), e.g. Am, F#m7, C/G, Bbmaj7, B7sus4, Gadd9, Dm7b5
_CHORD_CORE_RE = re.compile(
    r"^([A-G])([#b]?)"
    r"((?:maj|min|dim|aug|sus|add|m|M|[0-9]+|[#b][0-9]+|\([^)]*\))*)"
    r"(?:/([A-G])([#b]?))?$"
)

_BRACKET_TOKEN_RE = re.compile(r"\[([^\[\]\n]{1,24})\]")
_JS_STORE_RE = re.compile(r'class="js-store"\s+data-content="([^"]+)"')
_CH_TAG_RE = re.compile(r"\[ch\](.*?)\[/ch\]", re.S)
_SECTION_LINE_RE = re.compile(r"^\s*\[[^\[\]]+\]\s*$")
_PARENS_NOISE_RE = re.compile(
    r"\s*[\(\[]\s*(?:feat\.?|ft\.?|remaster(?:ed)?|live|acoustic|radio edit|version|official|lyrics?|"
    r"from\s+[\"'].*?[\"']|deluxe|bonus|explicit|clean)[^\)\]]*[\)\]]",
    re.I,
)


def sanitize_title(text: str, max_len: int = 64) -> str:
    """Return a filesystem-safe lowercase slug for cache filenames."""
    raw = unicodedata.normalize("NFKD", str(text or ""))
    ascii_only = raw.encode("ascii", "ignore").decode("ascii")
    slug = re.sub(r"[^a-zA-Z0-9]+", "_", ascii_only.lower()).strip("_")
    if max_len > 0 and len(slug) > max_len:
        slug = slug[:max_len].rstrip("_")
    return slug or "untitled"


def _clean_query_part(text: str) -> str:
    s = _PARENS_NOISE_RE.sub("", str(text or ""))
    s = re.sub(r"\s+", " ", s).strip()
    return s


def _transpose_note(letter: str, accidental: str, shift: int) -> str:
    idx = NOTE_TO_SEMITONE.get(letter + accidental)
    if idx is None:
        return letter + accidental
    return NOTES_SHARP[(idx + shift) % 12]


def transpose_chords(text: str, semitones: int) -> str:
    """Transpose bracketed `[Chord]` tokens by `semitones` (mod 12, sharps preference).

    Handles chord qualities (m, 7, maj7, sus4, add9, dim, aug, etc.) and slash bass
    notes (`[C/G]` -> `[D/A]` for +2). Leaves `[Section]` headers and lyrics untouched.
    """
    if not text:
        return text
    shift = int(semitones) % 12
    if shift == 0:
        return text

    def _repl(match: re.Match[str]) -> str:
        token = match.group(1)
        m = _CHORD_CORE_RE.match(token)
        if not m:
            return match.group(0)
        root_letter, root_acc, quality, bass_letter, bass_acc = m.groups()
        new_root = _transpose_note(root_letter, root_acc or "", shift)
        if bass_letter:
            new_bass = _transpose_note(bass_letter, bass_acc or "", shift)
            return f"[{new_root}{quality}/{new_bass}]"
        return f"[{new_root}{quality}]"

    return _BRACKET_TOKEN_RE.sub(_repl, text)


def _http_get(url: str, timeout: int = HTTP_TIMEOUT_S) -> str:
    """Fetch URL with descriptive User-Agent, timeout, and hard 256 KB cap."""
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read(MAX_RESPONSE_BYTES + 1)
        if len(raw) > MAX_RESPONSE_BYTES:
            raw = raw[:MAX_RESPONSE_BYTES]
        return raw.decode("utf-8", errors="replace")


def extract_ug_store(page_html: str) -> dict[str, Any]:
    """Extract and parse Ultimate Guitar's embedded `js-store` JSON payload."""
    m = _JS_STORE_RE.search(page_html)
    if not m:
        raise ValueError("Ultimate Guitar store payload not found in page")
    raw_json = html.unescape(m.group(1))
    data = json.loads(raw_json)
    return data.get("store", {}).get("page", {}).get("data", {})


def _format_version_label(
    version: Any,
    difficulty: str,
    rating: float,
    votes: int,
    capo: int | None = None,
    tab_type: str = "Chords",
) -> str:
    parts: list[str] = []
    if version:
        parts.append(f"v{version}")
    if tab_type and tab_type.lower() != "chords":
        parts.append(tab_type)
    if difficulty:
        parts.append(difficulty.lower())
    if capo and capo > 0:
        parts.append(f"Capo {capo}")
    if rating and rating > 0:
        if votes and votes > 0:
            parts.append(f"\u2605{rating:.1f} ({votes})")
        else:
            parts.append(f"\u2605{rating:.1f}")
    return " \u00b7 ".join(parts) if parts else "Chords"


def parse_ug_search_html(
    page_html: str,
    title: str = "",
    artist: str = "",
    max_versions: int = 15,
) -> list[dict[str, Any]]:
    """Parse UG search HTML into a ranked list of chord sheet version dicts."""
    page_data = extract_ug_store(page_html)
    results = page_data.get("results", [])
    if not isinstance(results, list):
        return []

    want_title = sanitize_title(title)
    want_artist = sanitize_title(artist)
    seen_urls: set[str] = set()
    items: list[tuple[tuple[Any, ...], dict[str, Any]]] = []

    for entry in results:
        if not isinstance(entry, dict):
            continue
        tab_type = str(entry.get("type") or "")
        if tab_type not in ("Chords", "Ukulele Chords"):
            continue
        url = str(entry.get("tab_url") or "").strip()
        if not url or url in seen_urls:
            continue
        seen_urls.add(url)

        tab_id = str(entry.get("id") or "")
        song_name = str(entry.get("song_name") or "").strip()
        artist_name = str(entry.get("artist_name") or "").strip()
        version = entry.get("version") or 1
        difficulty = str(entry.get("difficulty") or "").strip()
        try:
            rating = round(float(entry.get("rating") or 0.0), 2)
        except (TypeError, ValueError):
            rating = 0.0
        try:
            votes = int(entry.get("votes") or 0)
        except (TypeError, ValueError):
            votes = 0
        capo_raw = entry.get("capo")
        capo = int(capo_raw) if isinstance(capo_raw, int) and capo_raw > 0 else None

        label = _format_version_label(version, difficulty, rating, votes, capo, tab_type)

        # Ranking: prefer Chords over Ukulele, artist/title match, trusted votes, rating
        cand_title = sanitize_title(song_name)
        cand_artist = sanitize_title(artist_name)
        is_guitar = 1 if tab_type == "Chords" else 0
        artist_match = 1 if (want_artist and (want_artist in cand_artist or cand_artist in want_artist)) else 0
        title_match = 1 if (want_title and (want_title in cand_title or cand_title in want_title)) else 0
        has_votes = 1 if votes >= 5 else 0

        score = (is_guitar, title_match, artist_match, has_votes, round(rating, 1), votes)
        items.append(
            (
                score,
                {
                    "id": tab_id,
                    "url": url,
                    "title": song_name,
                    "artist": artist_name,
                    "version": version,
                    "difficulty": difficulty,
                    "rating": rating,
                    "votes": votes,
                    "capo": capo,
                    "type": tab_type,
                    "label": label,
                },
            )
        )

    items.sort(key=lambda pair: pair[0], reverse=True)
    return [pair[1] for pair in items[:max_versions]]


def _is_chord_only_line(line: str) -> bool:
    """Return True if a UG wiki line contains `[ch]...[/ch]` and no lyric words."""
    if "[ch]" not in line:
        return False
    stripped = _CH_TAG_RE.sub("", line)
    # Allow only whitespace and chord-chart punctuation outside [ch]...[/ch]
    cleaned = re.sub(r"[\s|/\-\(\)\*\.\,\:\+\u2013\u2014xX0-9]+", "", stripped)
    return cleaned == ""


def _merge_chord_and_lyric_line(chord_line: str, lyric_line: str) -> str:
    """Merge a chord-over-lyric pair into `[Chord]`-inline-lyric form."""
    # Find visual column of each [ch]...[/ch] token in chord_line (ignoring tag markup)
    placements: list[tuple[int, str]] = []
    visual_col = 0
    pos = 0
    for m in _CH_TAG_RE.finditer(chord_line):
        visual_col += m.start() - pos
        chord = m.group(1).strip()
        if chord:
            placements.append((visual_col, chord))
        visual_col += len(m.group(1))
        pos = m.end()

    if not placements:
        return lyric_line.rstrip()

    # Keep leading indentation aligned with chord_line before trimming
    lyric = lyric_line.rstrip()
    # Insert from right to left so column offsets stay valid
    out = lyric
    trailing: list[str] = []
    for col, chord in reversed(placements):
        token = f"[{chord}]"
        if col >= len(out):
            trailing.append(token)
        else:
            out = out[:col] + token + out[col:]

    if trailing:
        trailing.reverse()
        sep = " " if out and not out.endswith(" ") else ""
        out = out + sep + " ".join(trailing)

    return out.strip()


def normalize_ug_wiki_content(wiki_text: str) -> str:
    """Convert UG `[ch]`/`[tab]` chord sheet markup to normalized `[Chord]`-inline-lyric text."""
    text = str(wiki_text or "").replace("\r\n", "\n").replace("\r", "\n")
    text = text.replace("[tab]", "").replace("[/tab]", "")
    raw_lines = text.split("\n")

    out_lines: list[str] = []
    i = 0
    n = len(raw_lines)
    while i < n:
        line = raw_lines[i]
        if _is_chord_only_line(line):
            # Pair with the next line if it is a lyric line
            if i + 1 < n:
                nxt = raw_lines[i + 1]
                if nxt.strip() != "" and "[ch]" not in nxt and not _SECTION_LINE_RE.match(nxt):
                    out_lines.append(_merge_chord_and_lyric_line(line, nxt))
                    i += 2
                    continue
            # Standalone chord progression line (e.g. Intro / Instrumental)
            converted = _CH_TAG_RE.sub(lambda m: f"[{m.group(1).strip()}]", line)
            converted = re.sub(r"[ \t]{2,}", " ", converted).strip()
            out_lines.append(converted)
            i += 1
            continue

        if "[ch]" in line:
            converted = _CH_TAG_RE.sub(lambda m: f"[{m.group(1).strip()}]", line)
            out_lines.append(converted.rstrip())
        else:
            out_lines.append(line.rstrip())
        i += 1

    result = "\n".join(out_lines)
    result = re.sub(r"\n{3,}", "\n\n", result).strip()
    if len(result) > MAX_TEXT_CHARS:
        result = result[:MAX_TEXT_CHARS].rstrip() + "\n..."
    return result


def parse_ug_tab_html(page_html: str, url: str = "") -> dict[str, Any]:
    """Parse a UG tab page HTML into `{title, artist, id, url, version_label, capo, tonality, text}`."""
    page_data = extract_ug_store(page_html)
    tab = page_data.get("tab", {}) or {}
    tab_view = page_data.get("tab_view", {}) or {}
    meta = tab_view.get("meta", {}) if isinstance(tab_view.get("meta"), dict) else {}
    wiki_tab = tab_view.get("wiki_tab", {}) if isinstance(tab_view.get("wiki_tab"), dict) else {}
    wiki_content = str(wiki_tab.get("content") or "")

    if not wiki_content.strip():
        raise ValueError("Chord sheet content is empty or requires Ultimate Guitar Pro")

    song_name = str(tab.get("song_name") or "").strip()
    artist_name = str(tab.get("artist_name") or "").strip()
    tab_id = str(tab.get("id") or "")
    tab_url = str(tab.get("tab_url") or url or "").strip()
    version = tab.get("version") or 1
    difficulty = str(meta.get("difficulty") or tab.get("difficulty") or "").strip()
    try:
        rating = round(float(tab.get("rating") or 0.0), 2)
    except (TypeError, ValueError):
        rating = 0.0
    try:
        votes = int(tab.get("votes") or 0)
    except (TypeError, ValueError):
        votes = 0
    capo_raw = meta.get("capo")
    try:
        capo = int(capo_raw) if capo_raw else 0
    except (TypeError, ValueError):
        capo = 0
    tonality = str(meta.get("tonality") or tab.get("tonality_name") or "").strip()
    tab_type = str(tab.get("type") or "Chords")

    version_label = _format_version_label(version, difficulty, rating, votes, capo or None, tab_type)
    normalized_text = normalize_ug_wiki_content(wiki_content)

    return {
        "ok": True,
        "source": "ultimate-guitar",
        "id": tab_id,
        "url": tab_url,
        "title": song_name,
        "artist": artist_name,
        "version_label": version_label,
        "capo": capo,
        "tonality": tonality,
        "text": normalized_text,
    }


def _cache_path(cache_dir: Path, title: str, artist: str, version_id: str) -> Path:
    key = f"{title.strip().lower()}|{artist.strip().lower()}|{version_id.strip().lower()}"
    digest = hashlib.sha256(key.encode("utf-8")).hexdigest()[:10]
    fname = f"{sanitize_title(artist, 28)}__{sanitize_title(title, 36)}__{sanitize_title(version_id, 20)}_{digest}.json"
    return cache_dir / fname


def _prune_cache(cache_dir: Path, max_files: int = MAX_CACHE_FILES) -> None:
    try:
        files = sorted(
            (p for p in cache_dir.glob("*.json") if p.is_file()),
            key=lambda p: p.stat().st_mtime,
        )
        excess = len(files) - max_files
        for p in files[: max(0, excess)]:
            try:
                p.unlink()
            except OSError:
                pass
    except OSError:
        pass


def cache_read(cache_dir: Path, title: str, artist: str, version_id: str) -> dict[str, Any] | None:
    path = _cache_path(cache_dir, title, artist, version_id)
    if not path.is_file():
        return None
    try:
        raw = path.read_bytes()
        if len(raw) > MAX_RESPONSE_BYTES:
            return None
        data = json.loads(raw.decode("utf-8"))
        if isinstance(data, dict):
            # Touch mtime for LRU behavior
            try:
                os.utime(path, None)
            except OSError:
                pass
            return data
    except (OSError, ValueError):
        return None
    return None


def cache_write(cache_dir: Path, title: str, artist: str, version_id: str, payload: dict[str, Any]) -> None:
    try:
        encoded = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        if len(encoded) > MAX_RESPONSE_BYTES:
            return
        cache_dir.mkdir(parents=True, exist_ok=True)
        path = _cache_path(cache_dir, title, artist, version_id)
        tmp = path.with_suffix(".tmp")
        tmp.write_bytes(encoded)
        tmp.replace(path)
        _prune_cache(cache_dir)
    except OSError:
        pass


def _ug_search_query(query: str) -> str:
    url = "https://www.ultimate-guitar.com/search.php?search_type=title&value=" + urllib.parse.quote(query)
    return _http_get(url)


def search_chords(
    title: str,
    artist: str = "",
    cache_dir: Path | None = DEFAULT_CACHE_DIR,
    use_cache: bool = True,
) -> dict[str, Any]:
    """Search Ultimate Guitar for guitar chord versions of `(title, artist)`."""
    clean_title = _clean_query_part(title)
    clean_artist = _clean_query_part(artist)
    if not clean_title:
        return {"ok": False, "error": "Missing song title", "versions": []}

    if use_cache and cache_dir is not None:
        cached = cache_read(cache_dir, clean_title, clean_artist, "__search__")
        if cached and cached.get("ok") and isinstance(cached.get("versions"), list):
            cached["cached"] = True
            return cached

    query = f"{clean_title} {clean_artist}".strip()
    try:
        page_html = _ug_search_query(query)
        versions = parse_ug_search_html(page_html, title=clean_title, artist=clean_artist)
        # Fallback: if artist+title returned nothing, try title alone
        if not versions and clean_artist:
            page_html = _ug_search_query(clean_title)
            versions = parse_ug_search_html(page_html, title=clean_title, artist=clean_artist)
    except urllib.error.HTTPError as e:
        return {"ok": False, "error": f"Chord source returned HTTP {e.code}", "versions": []}
    except urllib.error.URLError as e:
        return {"ok": False, "error": f"Network error: {e.reason}", "versions": []}
    except Exception as e:
        return {"ok": False, "error": f"Search failed: {e}", "versions": []}

    if not versions:
        return {"ok": False, "error": f"No guitar chords found for \"{clean_title}\"", "versions": []}

    result = {
        "ok": True,
        "source": "ultimate-guitar",
        "query": query,
        "versions": versions,
        "cached": False,
    }
    if use_cache and cache_dir is not None:
        cache_write(cache_dir, clean_title, clean_artist, "__search__", result)
    return result


def fetch_chords(
    url: str,
    version_id: str = "",
    title: str = "",
    artist: str = "",
    cache_dir: Path | None = DEFAULT_CACHE_DIR,
    use_cache: bool = True,
) -> dict[str, Any]:
    """Fetch and parse a specific chord sheet URL, using disk cache if enabled."""
    target_url = str(url or "").strip()
    if not target_url:
        return {"ok": False, "error": "Missing chord sheet URL"}
    if not (target_url.startswith("https://") or target_url.startswith("http://")):
        return {"ok": False, "error": "Invalid chord sheet URL"}

    cache_id = version_id.strip() or hashlib.sha256(target_url.encode("utf-8")).hexdigest()[:12]
    clean_title = _clean_query_part(title)
    clean_artist = _clean_query_part(artist)

    if use_cache and cache_dir is not None:
        cached = cache_read(cache_dir, clean_title, clean_artist, cache_id)
        if cached and cached.get("ok") and cached.get("text"):
            cached["cached"] = True
            return cached

    try:
        page_html = _http_get(target_url)
        result = parse_ug_tab_html(page_html, url=target_url)
        result["cached"] = False
    except urllib.error.HTTPError as e:
        return {"ok": False, "error": f"Chord source returned HTTP {e.code}"}
    except urllib.error.URLError as e:
        return {"ok": False, "error": f"Network error: {e.reason}"}
    except Exception as e:
        return {"ok": False, "error": f"Could not load chords: {e}"}

    if use_cache and cache_dir is not None:
        cache_write(
            cache_dir,
            clean_title or result.get("title", ""),
            clean_artist or result.get("artist", ""),
            cache_id,
            result,
        )
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Fetch guitar chords for plasma-spicy-lyrics.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_search = sub.add_parser("search", help="Search chord versions for a song")
    p_search.add_argument("--title", required=True, help="Song title")
    p_search.add_argument("--artist", default="", help="Artist name")
    p_search.add_argument("--cache-dir", default=str(DEFAULT_CACHE_DIR))
    p_search.add_argument("--no-cache", action="store_true")

    p_fetch = sub.add_parser("fetch", help="Fetch and parse a chord sheet URL")
    p_fetch.add_argument("--url", required=True, help="Chord sheet URL")
    p_fetch.add_argument("--id", default="", help="Version ID for caching")
    p_fetch.add_argument("--title", default="", help="Song title for caching")
    p_fetch.add_argument("--artist", default="", help="Artist name for caching")
    p_fetch.add_argument("--cache-dir", default=str(DEFAULT_CACHE_DIR))
    p_fetch.add_argument("--no-cache", action="store_true")

    args = parser.parse_args(argv)
    cache_dir = Path(args.cache_dir).expanduser() if args.cache_dir else None

    if args.cmd == "search":
        res = search_chords(args.title, args.artist, cache_dir=cache_dir, use_cache=not args.no_cache)
    else:
        res = fetch_chords(
            args.url,
            version_id=args.id,
            title=args.title,
            artist=args.artist,
            cache_dir=cache_dir,
            use_cache=not args.no_cache,
        )

    sys.stdout.write(json.dumps(res, ensure_ascii=False) + "\n")
    return 0 if res.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
