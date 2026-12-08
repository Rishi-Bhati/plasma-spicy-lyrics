#!/usr/bin/env python3
import base64
import concurrent.futures
import gzip
import hashlib
import http.server
import json
import os
import re
import secrets
import select
import signal
import socket
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import threading
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lyricsStore as store  # noqa: E402

DATA_DIR = Path.home() / ".local" / "share" / "plasma-spicy-lyrics"
TOKEN_FILE = DATA_DIR / "spotify_token.json"
CACHE_DIR = Path.home() / ".cache" / "plasma-spicy-lyrics" / "spotify"
SCOPES = "user-read-playback-state user-read-currently-playing user-modify-playback-state user-read-playback-position"
USER_AGENT = "plasma-spicy-lyrics/1.0"

YOULYPLUS_HOSTS = [
    "https://lyricsplus.binimum.org",
    "https://lyricsplus.prjktla.my.id",
    "https://lyricsplus.prjktla.workers.dev",
    "https://lyricsplus-seven.vercel.app",
]

# Foreground (currently playing) provider requests get their own pool so queue prefetching
# can never starve them; background prefetch requests use a small separate pool.
FG_POOL = concurrent.futures.ThreadPoolExecutor(max_workers=16, thread_name_prefix="fg")
BG_POOL = concurrent.futures.ThreadPoolExecutor(max_workers=4, thread_name_prefix="bg")
PREFETCH_EXEC = concurrent.futures.ThreadPoolExecutor(max_workers=1, thread_name_prefix="prefetch")
CACHE_VERSION = 2
TOKEN_LOCK = threading.Lock()

g_stop = False


def _on_sig(_sig, _frame):
    global g_stop
    g_stop = True


signal.signal(signal.SIGINT, _on_sig)
signal.signal(signal.SIGTERM, _on_sig)


def load_token(client_id: str):
    if not TOKEN_FILE.exists():
        return None
    try:
        data = json.loads(TOKEN_FILE.read_text(encoding="utf-8"))
        if client_id and data.get("client_id") != client_id:
            return None
        if not data.get("refresh_token") and not data.get("access_token"):
            return None
        return data
    except Exception:
        return None


def save_token(data: dict):
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    tmp = TOKEN_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2), encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(TOKEN_FILE)


def http_post_form(url: str, form: dict, headers: dict = None, timeout: int = 10):
    body = urllib.parse.urlencode(form).encode("utf-8")
    hdrs = {"Content-Type": "application/x-www-form-urlencoded", "User-Agent": USER_AGENT}
    if headers:
        hdrs.update(headers)
    req = urllib.request.Request(url, data=body, headers=hdrs, method="POST")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def refresh_access_token(token_data: dict, client_secret: str = ""):
    refresh_tok = token_data.get("refresh_token")
    client_id = token_data.get("client_id", "")
    secret = client_secret or token_data.get("client_secret", "")
    if not refresh_tok or not client_id:
        return None
    form = {"grant_type": "refresh_token", "refresh_token": refresh_tok, "client_id": client_id}
    headers = {}
    if secret:
        basic = base64.b64encode(f"{client_id}:{secret}".encode("utf-8")).decode("ascii")
        headers["Authorization"] = f"Basic {basic}"
    resp = http_post_form("https://accounts.spotify.com/api/token", form, headers=headers)
    token_data["access_token"] = resp["access_token"]
    if resp.get("refresh_token"):
        token_data["refresh_token"] = resp["refresh_token"]
    if secret:
        token_data["client_secret"] = secret
    token_data["expires_at"] = time.time() + int(resp.get("expires_in", 3600))
    save_token(token_data)
    return token_data


def run_oauth(client_id: str, client_secret: str, redirect_uri: str) -> int:
    if not client_id:
        print("Client ID is required", file=sys.stderr)
        return 1
    if not redirect_uri:
        redirect_uri = "http://127.0.0.1:8898/login"

    parsed = urllib.parse.urlparse(redirect_uri)
    host = parsed.hostname or "127.0.0.1"
    port = parsed.port or 8898
    path_prefix = parsed.path or "/login"

    verifier = secrets.token_urlsafe(64)[:96]
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode("ascii")).digest()).rstrip(b"=").decode("ascii")
    state = secrets.token_urlsafe(24)

    result = {"code": None, "error": None}

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def do_GET(self):
            u = urllib.parse.urlparse(self.path)
            if u.path != path_prefix:
                self.send_response(404)
                self.end_headers()
                return
            qs = urllib.parse.parse_qs(u.query)
            if qs.get("state", [""])[0] != state:
                result["error"] = "State mismatch"
                self._reply(400, "Spotify authorization failed: state mismatch.")
                return
            if "error" in qs:
                result["error"] = qs["error"][0]
                self._reply(400, f"Spotify authorization denied: {result['error']}")
                return
            code = qs.get("code", [""])[0]
            if not code:
                result["error"] = "Missing authorization code"
                self._reply(400, "Missing authorization code.")
                return
            result["code"] = code
            self._reply(200, "Spotify authorized! You can close this tab and return to Plasma.")

        def _reply(self, code: int, msg: str):
            body = f"<html><body style='font-family:sans-serif;background:#111;color:#fff;padding:32px'><h3>{msg}</h3></body></html>".encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    http.server.HTTPServer.allow_reuse_address = True
    try:
        srv = http.server.HTTPServer((host, port), Handler)
    except OSError as exc:
        print(f"Could not bind {host}:{port}: {exc}", file=sys.stderr)
        return 1

    auth_params = urllib.parse.urlencode({
        "client_id": client_id,
        "response_type": "code",
        "redirect_uri": redirect_uri,
        "code_challenge_method": "S256",
        "code_challenge": challenge,
        "state": state,
        "scope": SCOPES,
    })
    auth_url = f"https://accounts.spotify.com/authorize?{auth_params}"
    try:
        subprocess.Popen(["xdg-open", auth_url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        print(f"Open: {auth_url}", flush=True)

    srv.timeout = 1.0
    deadline = time.time() + 120.0
    while not g_stop and time.time() < deadline and result["code"] is None and result["error"] is None:
        srv.handle_request()
    srv.server_close()

    if result["error"] or not result["code"]:
        print(result["error"] or "Timed out waiting for Spotify callback", file=sys.stderr)
        return 1

    form = {
        "grant_type": "authorization_code",
        "code": result["code"],
        "redirect_uri": redirect_uri,
        "client_id": client_id,
        "code_verifier": verifier,
    }
    headers = {}
    if client_secret:
        basic = base64.b64encode(f"{client_id}:{client_secret}".encode("utf-8")).decode("ascii")
        headers["Authorization"] = f"Basic {basic}"
    try:
        tok = http_post_form("https://accounts.spotify.com/api/token", form, headers=headers)
    except Exception as exc:
        print(f"Token exchange failed: {exc}", file=sys.stderr)
        return 1

    saved = {
        "client_id": client_id,
        "client_secret": client_secret,
        "redirect_uri": redirect_uri,
        "access_token": tok["access_token"],
        "refresh_token": tok.get("refresh_token", ""),
        "expires_at": time.time() + int(tok.get("expires_in", 3600)),
    }
    save_token(saved)
    print("AUTH_OK", flush=True)
    return 0


# ---- Minimal stdlib RFC 6455 WebSocket client -------------------------------

class SimpleWS:
    def __init__(self, url: str):
        u = urllib.parse.urlparse(url)
        host = u.hostname or "127.0.0.1"
        port = u.port or 80
        path = u.path or "/"
        if u.query:
            path += "?" + u.query

        self.sock = socket.create_connection((host, port), timeout=5)
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        req = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n"
        ).encode("ascii")
        self.sock.sendall(req)

        buf = b""
        while b"\r\n\r\n" not in buf and len(buf) < 4096:
            chunk = self.sock.recv(1024)
            if not chunk:
                raise ConnectionError("WebSocket handshake closed")
            buf += chunk
        if b" 101 " not in buf.split(b"\r\n", 1)[0]:
            raise ConnectionError("WebSocket handshake rejected")
        self.sock.settimeout(None)

    def send_text(self, text: str):
        self._send_frame(0x1, text.encode("utf-8"))

    def _send_frame(self, opcode: int, payload: bytes):
        n = len(payload)
        hdr = bytearray([0x80 | (opcode & 0x0F)])
        if n < 126:
            hdr.append(0x80 | n)
        elif n <= 0xFFFF:
            hdr.append(0x80 | 126)
            hdr.extend(struct.pack("!H", n))
        else:
            hdr.append(0x80 | 127)
            hdr.extend(struct.pack("!Q", n))
        mask = os.urandom(4)
        hdr.extend(mask)
        masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
        self.sock.sendall(bytes(hdr) + masked)

    def _recv_exact(self, n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("WebSocket closed")
            buf.extend(chunk)
        return bytes(buf)

    def poll_messages(self, timeout_s: float):
        msgs = []
        deadline = time.monotonic() + timeout_s
        while not g_stop:
            rem = max(0.0, deadline - time.monotonic())
            r, _, _ = select.select([self.sock], [], [], rem)
            if not r:
                break
            hdr = self._recv_exact(2)
            opcode = hdr[0] & 0x0F
            masked = (hdr[1] & 0x80) != 0
            plen = hdr[1] & 0x7F
            if plen == 126:
                plen = struct.unpack("!H", self._recv_exact(2))[0]
            elif plen == 127:
                plen = struct.unpack("!Q", self._recv_exact(8))[0]
            mask = self._recv_exact(4) if masked else b""
            payload = self._recv_exact(plen) if plen else b""
            if masked and payload:
                payload = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
            if opcode == 0x8:
                raise ConnectionError("WebSocket closed by server")
            elif opcode == 0x9:
                self._send_frame(0xA, payload)
            elif opcode == 0x1:
                msgs.append(payload.decode("utf-8", errors="replace"))
            deadline = 0.0  # drain any already-buffered frames without sleeping again
        return msgs

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass


# ---- Lyric parsing & scoring (matching waybar-lyric formats) -----------------

def parse_ts_ns(s: str) -> int:
    s = (s or "").strip()
    if not s:
        return 0
    if s.endswith("s") and ":" not in s:
        return int(float(s[:-1]) * 1_000_000_000)
    parts = s.split(":")
    try:
        if len(parts) == 3:
            return int((int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])) * 1_000_000_000)
        if len(parts) == 2:
            return int((int(parts[0]) * 60 + float(parts[1])) * 1_000_000_000)
        return int(float(s) * 1_000_000_000)
    except ValueError:
        return 0


def parse_ttml(xml_text: str):
    if not xml_text or "<tt" not in xml_text:
        return []
    root = ET.fromstring(xml_text)
    lines = [{"time": 0, "line": ""}]
    for p in root.iter():
        if not p.tag.endswith("}p") and p.tag != "p":
            continue
        p_begin = parse_ts_ns(p.attrib.get("begin", ""))
        words = []
        text_parts = []
        spans = [c for c in p if c.tag.endswith("}span") or c.tag == "span"]
        if spans:
            if p.text and p.text.strip():
                text_parts.append(p.text.strip())
            for idx, sp in enumerate(spans):
                role = ""
                for k, v in sp.attrib.items():
                    if k.endswith("role"):
                        role = v
                if role == "x-bg":
                    continue
                wtxt = "".join(sp.itertext())
                if not wtxt:
                    continue
                sb = parse_ts_ns(sp.attrib.get("begin", "")) or p_begin
                se = parse_ts_ns(sp.attrib.get("end", ""))
                tail = sp.tail or ""
                has_space = bool(tail and not tail.strip() and " " in tail) or wtxt.endswith(" ")
                words.append({"start": sb, "end": se if se > sb else 0, "word": wtxt})
                text_parts.append(wtxt.strip())
                if (has_space or (idx + 1 < len(spans) and not wtxt.endswith("-"))) and not wtxt.endswith(" "):
                    words.append({"start": -1, "end": -1, "word": " "})
                if tail.strip():
                    text_parts.append(tail.strip())
            line_text = " ".join(x for x in text_parts if x).strip()
        else:
            line_text = "".join(p.itertext()).strip()
        if line_text or words:
            entry = {"time": p_begin, "line": line_text}
            if words:
                entry["words"] = words
            lines.append(entry)
    lines.sort(key=lambda x: x["time"])
    return lines


LRC_TAG_RE = re.compile(r"\[(\d+):(\d+(?:\.\d+)?)\]")
ENH_WORD_RE = re.compile(r"<(\d+):(\d+(?:\.\d+)?)>([^<]*)")


def parse_lrc(text: str):
    lines = [{"time": 0, "line": ""}]
    for raw in (text or "").splitlines():
        tags = list(LRC_TAG_RE.finditer(raw))
        if not tags:
            continue
        content = LRC_TAG_RE.sub("", raw).strip()
        for m in tags:
            ts = int((int(m.group(1)) * 60 + float(m.group(2))) * 1_000_000_000)
            ewords = list(ENH_WORD_RE.finditer(content))
            if ewords:
                words = []
                plain = []
                for wi, wm in enumerate(ewords):
                    wt = wm.group(3)
                    ws = int((int(wm.group(1)) * 60 + float(wm.group(2))) * 1_000_000_000)
                    if wi > 0 and wt.startswith(" "):
                        words.append({"start": -1, "end": -1, "word": " "})
                        wt = wt.lstrip(" ")
                    if wt:
                        words.append({"start": ws, "end": 0, "word": wt})
                        plain.append(wt.strip())
                lines.append({"time": ts, "line": " ".join(plain), "words": words})
            else:
                lines.append({"time": ts, "line": content})
    lines.sort(key=lambda x: x["time"])
    return lines


def parse_lyricsfile(text: str):
    # Minimal parser for lrclib YAML lyricsfile (lines + optional word start_ms/end_ms)
    lines = [{"time": 0, "line": ""}]
    cur_line = None
    cur_word = None
    in_lines = False
    for raw in (text or "").splitlines():
        if raw.startswith("lines:"):
            in_lines = True
            continue
        if not in_lines:
            continue
        if raw.startswith("- text:"):
            if cur_word and cur_line is not None:
                cur_line["words"].append(cur_word)
                cur_word = None
            if cur_line is not None:
                lines.append(cur_line)
            val = raw[7:].strip().strip("'\"")
            cur_line = {"time": 0, "line": val, "words": []}
        elif cur_line is not None:
            s = raw.strip()
            if s.startswith("start_ms:") and cur_word is None:
                cur_line["time"] = int(float(s.split(":", 1)[1].strip()) * 1_000_000)
            elif s.startswith("- text:"):
                if cur_word:
                    cur_line["words"].append(cur_word)
                wval = s[7:].strip().strip("'\"").replace("''", "'")
                cur_word = {"start": 0, "end": 0, "word": wval}
            elif cur_word is not None and s.startswith("start_ms:"):
                cur_word["start"] = int(float(s.split(":", 1)[1].strip()) * 1_000_000)
            elif cur_word is not None and s.startswith("end_ms:"):
                cur_word["end"] = int(float(s.split(":", 1)[1].strip()) * 1_000_000)
    if cur_word and cur_line is not None:
        cur_line["words"].append(cur_word)
    if cur_line is not None:
        lines.append(cur_line)
    for l in lines:
        if not l.get("words"):
            l.pop("words", None)
    return lines


YRC_LINE_RE = re.compile(r"^\[(\d+),(\d+)\](.*)$")
YRC_WORD_RE = re.compile(r"\((\d+),(\d+),\d+\)([^\(]*)")


def parse_yrc(text: str):
    lines = [{"time": 0, "line": ""}]
    for raw in (text or "").splitlines():
        m = YRC_LINE_RE.match(raw.strip())
        if not m:
            continue
        ts = int(m.group(1)) * 1_000_000
        rest = m.group(3)
        words = []
        txt_parts = []
        for wm in YRC_WORD_RE.finditer(rest):
            ws = int(wm.group(1)) * 1_000_000
            wd = int(wm.group(2)) * 1_000_000
            wt = wm.group(3)
            if wt == " ":
                words.append({"start": -1, "end": -1, "word": " "})
            elif wt:
                words.append({"start": ws, "end": ws + wd, "word": wt})
                txt_parts.append(wt)
        entry = {"time": ts, "line": "".join(txt_parts).strip()}
        if words:
            entry["words"] = words
        lines.append(entry)
    lines.sort(key=lambda x: x["time"])
    return lines


def str_sim(a: str, b: str) -> float:
    a, b = store.norm_text(a), store.norm_text(b)
    if a == b:
        return 1.0
    if not a or not b:
        return 0.0
    if len(a) < len(b):
        a, b = b, a
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a):
        cur = [i + 1]
        for j, cb in enumerate(b):
            cur.append(min(prev[j + 1] + 1, cur[j] + 1, prev[j] + (0 if ca == cb else 1)))
        prev = cur
    dist = prev[-1]
    thresh = max(len(a), len(b)) // 2
    if dist > thresh or thresh == 0:
        return 0.0
    score = 1.0 - dist / thresh
    if a.startswith(b) or b.startswith(a):
        score = min(1.0, score + 0.1)
    return score


def title_sim(want: str, got: str) -> float:
    return max(str_sim(want, got), str_sim(store.clean_title(want), store.clean_title(got)))


def artist_sim(want: str, got: str) -> float:
    return max(str_sim(want, got), str_sim(store.primary_artist(want), store.primary_artist(got)))


def dur_sim(a_ms: float, b_ms: float) -> float:
    if a_ms <= 0 or b_ms <= 0:
        return 0.0
    return max(0.0, 1.0 - abs(a_ms - b_ms) / 7000.0)


def word_sync_score(lines) -> float:
    return store.word_sync_ratio(lines)


def evaluate(lines, dur_ms: int, match: float):
    """Score a candidate, or None when it is clearly partial/broken (too few lines, lyrics that
    stop well before the song ends, or lyrics that run far past it)."""
    if not lines or not store.is_complete(lines, dur_ms):
        return None
    q = store.quality(lines, dur_ms)
    cov = min(q["coverage"] / 0.75, 1.0) if dur_ms > 0 else 1.0
    return match * 1.0 + cov * 1.0 + q["wordSync"] * 0.8 + min(q["lines"], 25) / 25.0 * 0.4


def fetch_json(url: str, headers=None, timeout: float = 4.0):
    hdrs = {"User-Agent": USER_AGENT}
    if headers:
        hdrs.update(headers)
    req = urllib.request.Request(url, headers=hdrs)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def fetch_ttml_provider(url: str, dur_ms: int, timeout: float = 4.0):
    data = fetch_json(url, timeout=timeout)
    lines = parse_ttml(data.get("ttml", ""))
    sc = evaluate(lines, dur_ms, 0.8)
    return (sc, lines, url.split("/")[2]) if sc is not None else None


def fetch_lrclib(title: str, artist: str, album: str, dur_ms: int, timeout: float = 4.0):
    qs = urllib.parse.urlencode({"track_name": title, "artist_name": artist})
    items = fetch_json(f"https://lrclib.net/api/search?{qs}", timeout=timeout)
    best = None
    for it in items or []:
        if not it.get("syncedLyrics") and not it.get("lyricsfile"):
            continue
        match = (
            dur_sim(dur_ms, float(it.get("duration", 0)) * 1000.0) * 2.0
            + title_sim(title, it.get("trackName", "")) * 2.0
            + artist_sim(artist, it.get("artistName", ""))
            + str_sim(album, it.get("albumName", "")) * 0.5
        ) / 5.5
        if match <= 0.5:
            continue
        try:
            lines = parse_lyricsfile(it["lyricsfile"]) if it.get("lyricsfile") else parse_lrc(it["syncedLyrics"])
        except Exception:
            continue
        sc = evaluate(lines, dur_ms, match)
        if sc is not None and (best is None or sc > best[0]):
            best = (sc, lines, "lrclib")
    return best


def fetch_netease(title: str, artist: str, album: str, dur_ms: int, timeout: float = 2.5):
    hdrs = {"Referer": "https://music.163.com"}
    qs = urllib.parse.urlencode({"s": f"{title} {artist}", "type": "1", "limit": "6"})
    res = fetch_json(f"https://music.163.com/api/search/get?{qs}", headers=hdrs, timeout=timeout)
    songs = (res.get("result") or {}).get("songs") or []
    cands = []
    for s in songs:
        artists_str = ", ".join(a.get("name", "") for a in (s.get("artists") or []))
        match = (
            dur_sim(dur_ms, float(s.get("duration", 0))) * 2.0
            + title_sim(title, s.get("name", "")) * 2.0
            + artist_sim(artist, artists_str)
        ) / 5.0
        if match > 0.5:
            cands.append((match, s))
    cands.sort(key=lambda x: x[0], reverse=True)
    best = None
    for match, s in cands[:2]:
        sh = fetch_json(
            f"https://music.163.com/api/song/lyric/v1?id={s.get('id')}&cp=false&lv=0&tv=0&rv=0&kv=0&yv=0&ytv=0&yrv=0",
            headers=hdrs,
            timeout=timeout,
        )
        if sh.get("pureMusic"):
            continue
        yrc_txt = (sh.get("yrc") or {}).get("lyric", "")
        lrc_txt = (sh.get("lrc") or {}).get("lyric", "")
        lines = parse_yrc(yrc_txt) if yrc_txt.strip() else parse_lrc(lrc_txt)
        sc = evaluate(lines, dur_ms, match)
        if sc is not None and (best is None or sc > best[0]):
            best = (sc, lines, "netease")
    return best


def _read_cache(cache_path: Path, dur_ms: int):
    try:
        with gzip.open(cache_path, "rt", encoding="utf-8") as f:
            cached = json.load(f)
        lines = cached.get("lines") or []
        # Older caches may hold a partial match (e.g. 10 lines of a 3-minute song): ignore those.
        if lines and store.is_complete(lines, dur_ms):
            return lines
    except Exception:
        pass
    return None


def _write_cache(cache_path: Path, lines):
    try:
        tmp_path = cache_path.with_name(cache_path.name + ".tmp")
        with gzip.open(tmp_path, "wt", encoding="utf-8") as f:
            json.dump({"v": CACHE_VERSION, "lines": lines}, f)
        tmp_path.replace(cache_path)
    except Exception:
        pass


def _store_save(store_dir, lines, sp_id, title, artists, album, dur_ms, source, force=False):
    if not store_dir or not lines:
        return
    try:
        store.save(store_dir, lines, title=title, artist=(artists[0] if artists else ""), artists=artists,
                   album=album, duration_ms=dur_ms, spotify_id=sp_id, source=source, force=force)
    except Exception:
        pass


def get_lyrics_for_track(track_id: str, title: str, artists, album: str, dur_ms: int,
                         bypass_cache: bool = False, pool=None, budget_s: float = 5.0, store_dir: str = ""):
    """Returns (lines, origin) where origin is "store" | "cache" | "online" | ""."""
    if isinstance(artists, str):
        artists = [artists] if artists else []
    artists = [a for a in (artists or []) if a]
    artist = artists[0] if artists else ""
    pool = pool or FG_POOL

    # 1. Local saved lyrics first: zero network, works fully offline.
    if store_dir and not bypass_cache:
        try:
            hit = store.lookup(store_dir, title, artist, artists, track_id, dur_ms)
            if hit and hit.get("lines"):
                return hit["lines"], "store"
        except Exception:
            pass

    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    cache_path = CACHE_DIR / f"{track_id}.json.gz"
    if not bypass_cache and track_id and cache_path.exists():
        cached = _read_cache(cache_path, dur_ms)
        if cached:
            _store_save(store_dir, cached, track_id, title, artists, album, dur_ms, "spotify-direct-cache")
            return cached, "cache"

    # 2. Online. Search with the cleaned title ("City Of Stars" instead of
    #    'City Of Stars - From "La La Land" Soundtrack') and the primary artist.
    ct = store.clean_title(title)
    pa = store.primary_artist(artist)
    dur_s = str(int(round(dur_ms / 1000))) if dur_ms > 0 else ""
    q_yl = {"title": ct, "artist": pa, "album": album}
    if dur_s:
        q_yl["duration"] = dur_s
    q_yl = urllib.parse.urlencode(q_yl)
    q_bl = urllib.parse.urlencode({"song": ct, "artist": pa, "album": album})

    pending = set()
    for host in YOULYPLUS_HOSTS:
        pending.add(pool.submit(fetch_ttml_provider, f"{host}/v1/ttml/get?{q_yl}", dur_ms, 4.0))
    pending.add(pool.submit(fetch_ttml_provider, f"https://unison.boidu.dev/lyrics?{q_bl}", dur_ms, 4.0))
    pending.add(pool.submit(fetch_lrclib, ct, pa, album, dur_ms, 4.0))
    if ct != title:
        pending.add(pool.submit(fetch_lrclib, title, artist, album, dur_ms, 4.0))
    pending.add(pool.submit(fetch_netease, ct, pa, album, dur_ms, 2.5))

    best = None
    start = time.monotonic()
    deadline = start + budget_s
    while pending:
        rem = deadline - time.monotonic()
        if rem <= 0:
            break
        done, pending = concurrent.futures.wait(pending, timeout=rem, return_when=concurrent.futures.FIRST_COMPLETED)
        if not done:
            break
        for fut in done:
            try:
                r = fut.result()
            except Exception:
                r = None
            if not r or not r[1]:
                continue
            if best is None or r[0] > best[0]:
                best = r
            q = store.quality(r[1], dur_ms)
            if q["wordSync"] >= 0.5 and q["coverage"] >= 0.7:
                # Complete word-synced lyrics: give a sibling a brief chance to beat it, then go.
                deadline = min(deadline, time.monotonic() + 0.25)
            else:
                # Complete line-synced lyrics: wait a little longer for a word-synced provider.
                deadline = min(deadline, max(time.monotonic() + 0.4, start + 2.0))
    for fut in pending:
        fut.cancel()

    if not best:
        return [], ""
    lines = best[1]
    if track_id:
        _write_cache(cache_path, lines)
    _store_save(store_dir, lines, track_id, title, artists, album, dur_ms, "spotify-direct:" + str(best[2]), force=bypass_cache)
    return lines, "online"


# ---- Spotify API client -----------------------------------------------------

def spotify_api(method: str, path: str, token_data: dict, client_secret: str, timeout: float = 5.0):
    with TOKEN_LOCK:
        if time.time() >= float(token_data.get("expires_at", 0)) - 60:
            refresh_access_token(token_data, client_secret)
        access_tok = token_data["access_token"]

    def _do(tok):
        req = urllib.request.Request(
            f"https://api.spotify.com{path}",
            data=(b"" if method in ("PUT", "POST") else None),
            headers={"Authorization": f"Bearer {tok}", "User-Agent": USER_AGENT},
            method=method,
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                if resp.status == 204:
                    return 204, None, dict(resp.headers)
                raw = resp.read().decode("utf-8")
                try:
                    body = json.loads(raw) if raw else None
                except ValueError:
                    body = None
                return resp.status, body, dict(resp.headers)
        except urllib.error.HTTPError as e:
            return e.code, None, dict(e.headers or {})

    code, body, hdrs = _do(access_tok)
    if code == 401:
        with TOKEN_LOCK:
            refresh_access_token(token_data, client_secret)
            access_tok = token_data["access_token"]
        code, body, hdrs = _do(access_tok)
    return code, body, hdrs


def _track_meta(item: dict):
    artists = [a.get("name", "") for a in (item.get("artists") or []) if a.get("name")]
    return (
        item.get("name") or "",
        artists,
        (item.get("album") or {}).get("name") or "",
        int(item.get("duration_ms") or 0),
    )


def _prefetch_worker(token_data: dict, client_secret: str, current_sp_id: str, not_found_ids: set,
                     inflight: set, lock: threading.Lock, store_dir: str):
    """Runs on PREFETCH_EXEC (one at a time); provider requests go to BG_POOL only."""
    try:
        code, qdata, _ = spotify_api("GET", "/v1/me/player/queue", token_data, client_secret)
        if code != 200 or not qdata:
            return
        targets = []
        seen = {current_sp_id}
        for qitem in qdata.get("queue") or []:
            if not isinstance(qitem, dict) or qitem.get("type") != "track":
                continue
            qid = qitem.get("id") or ""
            if not qid or qid in seen:
                continue
            seen.add(qid)
            targets.append(qitem)
            if len(targets) >= 2:
                break

        for t in targets:
            if g_stop:
                return
            qid = t["id"]
            t_title, t_artists, t_album, t_dur = _track_meta(t)
            if store_dir and store.lookup(store_dir, t_title, t_artists[0] if t_artists else "", t_artists, qid, t_dur):
                continue
            cache_path = CACHE_DIR / f"{qid}.json.gz"
            if cache_path.exists() and _read_cache(cache_path, t_dur):
                if store_dir:
                    get_lyrics_for_track(qid, t_title, t_artists, t_album, t_dur, False, BG_POOL, 8.0, store_dir)
                continue
            with lock:
                if qid in not_found_ids or qid in inflight:
                    continue
                inflight.add(qid)
            try:
                res, _origin = get_lyrics_for_track(qid, t_title, t_artists, t_album, t_dur, False, BG_POOL, 8.0, store_dir)
                if not res:
                    with lock:
                        not_found_ids.add(qid)
            except Exception:
                pass
            finally:
                with lock:
                    inflight.discard(qid)
    except Exception:
        pass


def _empty_tick(**extra):
    msg = {"type": "spotify_tick", "source": "spotify", "authNeeded": False, "id": "", "alt": ""}
    msg.update(extra)
    return json.dumps(msg)


def run_bridge(ws_url: str, client_id: str, client_secret: str, store_dir: str = "") -> int:
    ws = SimpleWS(ws_url)
    ws.send_text(json.dumps({"type": "hello", "source": "spotify", "pid": os.getpid()}))

    last_track_id = ""
    cached_lines = []
    lines_origin = ""
    sent_lines_for = ""
    not_found_ids = set()
    prefetch_inflight = set()
    state_lock = threading.Lock()
    lyric_executor = concurrent.futures.ThreadPoolExecutor(max_workers=2, thread_name_prefix="lyric")
    lyric_future = None
    lyric_future_id = ""
    lyric_future_force = False
    last_queue_check = 0.0
    prefetch_future = None
    retry_until = 0.0
    fail_count = 0
    ctx = {"is_playing": None, "device_id": "", "disallows": {}}

    def handle_messages(msgs, token_data):
        """Process commands; returns the last meaningful action."""
        last = ""
        for raw in msgs:
            action, result = _handle_cmd(raw, token_data, client_secret, ctx)
            if result is not None:
                ws.send_text(json.dumps(dict(result, type="cmd_result", source="spotify", action=action)))
            if action:
                last = action
        return last

    try:
        while not g_stop:
            token_data = load_token(client_id)
            if not token_data:
                ws.send_text(json.dumps({"type": "spotify_tick", "source": "spotify", "authNeeded": True, "id": "", "alt": ""}))
                ws.poll_messages(4.0)
                continue

            now_m = time.monotonic()
            if now_m < retry_until:
                handle_messages(ws.poll_messages(min(2.0, retry_until - now_m)), token_data)
                continue

            t0 = time.monotonic()
            try:
                code, state, hdrs = spotify_api("GET", "/v1/me/player", token_data, client_secret, timeout=4.0)
            except Exception:
                # Network down (or token refresh failing): after two misses tell the widget so it
                # falls back to local MPRIS + saved lyrics instead of freezing on a stale state.
                fail_count += 1
                if fail_count >= 2:
                    last_track_id = ""
                    cached_lines = []
                    sent_lines_for = ""
                    ctx["is_playing"] = None
                    ws.send_text(_empty_tick(offline=True))
                handle_messages(ws.poll_messages(2.5), token_data)
                continue
            fail_count = 0
            t1 = time.monotonic()

            if code == 429:
                wait_s = int(hdrs.get("Retry-After", "5") or "5")
                retry_until = time.monotonic() + max(5, wait_s)
                continue

            if code == 204 or not state or not state.get("item") or state.get("currently_playing_type") != "track":
                last_track_id = ""
                cached_lines = []
                sent_lines_for = ""
                ctx["is_playing"] = None
                ctx["device_id"] = ""
                ws.send_text(_empty_tick())
                handle_messages(ws.poll_messages(3.0), token_data)
                continue

            item = state["item"]
            sp_id = item.get("id") or ""
            track_id = f"spotify-direct-{sp_id}"
            title, artists, album, dur_ms = _track_meta(item)
            artist = artists[0] if artists else ""
            images = (item.get("album") or {}).get("images") or []
            cover = images[0].get("url", "") if images else ""
            prog_ms = int(state.get("progress_ms") or 0)
            is_playing = bool(state.get("is_playing"))
            if is_playing:
                prog_ms += int((t1 - t0) * 500)
            device = state.get("device") or {}
            ctx["is_playing"] = is_playing
            ctx["device_id"] = device.get("id") or ""
            ctx["disallows"] = (state.get("actions") or {}).get("disallows") or {}

            track_just_changed = (track_id != last_track_id)
            if track_just_changed:
                last_track_id = track_id
                cached_lines = []
                lines_origin = ""
                sent_lines_for = ""
                if sp_id:
                    # Saved lyrics / cache are read synchronously (no network) for an instant load.
                    try:
                        hit = store.lookup(store_dir, title, artist, artists, sp_id, dur_ms) if store_dir else None
                        if hit and hit.get("lines"):
                            cached_lines, lines_origin = hit["lines"], "store"
                        elif (CACHE_DIR / f"{sp_id}.json.gz").exists():
                            c = _read_cache(CACHE_DIR / f"{sp_id}.json.gz", dur_ms)
                            if c:
                                cached_lines, lines_origin = c, "cache"
                                _store_save(store_dir, c, sp_id, title, artists, album, dur_ms, "spotify-direct-cache")
                    except Exception:
                        pass
                if not cached_lines:
                    with state_lock:
                        skip = (sp_id in not_found_ids)
                    if sp_id and not skip:
                        lyric_future_id = track_id
                        lyric_future_force = False
                        lyric_future = lyric_executor.submit(
                            get_lyrics_for_track, sp_id, title, artists, album, dur_ms, False, FG_POOL, 5.0, store_dir
                        )
                    else:
                        lyric_future = None

            if lyric_future is not None and not lyric_future.done():
                try:
                    lyric_future.result(timeout=0.05)
                except Exception:
                    pass

            if lyric_future is not None and lyric_future.done():
                if lyric_future_id == track_id:
                    try:
                        res_lines, origin = lyric_future.result()
                        if res_lines:
                            cached_lines, lines_origin = res_lines, origin
                            sent_lines_for = ""
                        elif not lyric_future_force or not cached_lines:
                            with state_lock:
                                not_found_ids.add(sp_id)
                    except Exception:
                        with state_lock:
                            not_found_ids.add(sp_id)
                lyric_future = None

            now_q = time.monotonic()
            if sp_id and (track_just_changed or (is_playing and now_q - last_queue_check > 20.0))                     and (prefetch_future is None or prefetch_future.done()):
                last_queue_check = now_q
                prefetch_future = PREFETCH_EXEC.submit(
                    _prefetch_worker, token_data, client_secret, sp_id, not_found_ids, prefetch_inflight, state_lock, store_dir
                )

            if lyric_future is not None and (not cached_lines or lyric_future_force):
                alt = "getting"
            elif cached_lines:
                alt = "lyric" if is_playing else "paused"
            else:
                alt = "no_lyric"

            pct = int(round((prog_ms * 100.0) / dur_ms)) if dur_ms > 0 else 0
            payload = {
                "type": "spotify_tick",
                "source": "spotify",
                "authNeeded": False,
                "id": track_id,
                "player": "spotify-direct",
                "alt": alt,
                "percentage": pct,
                "fromStore": lines_origin == "store",
                "text": f"{artist} - {title}" if artist else title,
                "info": {
                    "player": "spotify-direct",
                    "id": track_id,
                    "spotifyId": sp_id,
                    "title": title,
                    "artist": artist,
                    "artists": artists,
                    "album": album,
                    "cover": cover,
                    "url": item.get("uri") or "",
                    "device": device.get("name") or "",
                    "status": "Playing" if is_playing else "Paused",
                    "position": prog_ms * 1_000_000,
                    "length": dur_ms * 1_000_000,
                },
            }
            if cached_lines and sent_lines_for != track_id:
                payload["lines"] = cached_lines
                sent_lines_for = track_id

            ws.send_text(json.dumps(payload))

            if lyric_future is not None:
                poll_wait = 0.25
            elif is_playing and dur_ms > 0 and (dur_ms - prog_ms) <= 2200:
                poll_wait = 0.55
            elif is_playing:
                poll_wait = 1.2
            else:
                poll_wait = 3.0

            for raw in ws.poll_messages(poll_wait):
                action = handle_messages([raw], token_data)
                if action == "retry" and sp_id:
                    # Bypass saved/cached copies, refetch online and overwrite the saved file.
                    with state_lock:
                        not_found_ids.discard(sp_id)
                    lyric_future_id = track_id
                    lyric_future_force = True
                    lyric_future = lyric_executor.submit(
                        get_lyrics_for_track, sp_id, title, artists, album, dur_ms, True, FG_POOL, 6.0, store_dir
                    )
                    break
                elif action in ("play-pause", "next", "previous", "seek"):
                    time.sleep(0.15)
                    break
                elif action == "poll":
                    break
    finally:
        lyric_executor.shutdown(wait=False)
        ws.close()
    return 0


_CMD_ENDPOINTS = {
    "pause": ("PUT", "/v1/me/player/pause", "pausing"),
    "play": ("PUT", "/v1/me/player/play", "resuming"),
    "next": ("POST", "/v1/me/player/next", "skipping_next"),
    "previous": ("POST", "/v1/me/player/previous", "skipping_prev"),
    "seek": ("PUT", "/v1/me/player/seek", "seeking"),
}


def exec_player_cmd(action: str, pos_ms: int, token_data: dict, client_secret: str, ctx: dict) -> dict:
    """Runs one transport command against the Web API. Never raises.
    Returns {"ok": bool, "code": int, "reason": str} so the widget can fall back to local MPRIS."""
    try:
        if action == "play-pause":
            playing = ctx.get("is_playing")
            if playing is None:
                c, st, _ = spotify_api("GET", "/v1/me/player", token_data, client_secret, timeout=3.0)
                if c != 200 or not st:
                    return {"ok": False, "code": c, "reason": "no-active-device"}
                playing = bool(st.get("is_playing"))
                ctx["device_id"] = (st.get("device") or {}).get("id") or ""
                ctx["disallows"] = (st.get("actions") or {}).get("disallows") or {}
            key = "pause" if playing else "play"
        elif action in ("next", "previous", "seek"):
            key = action
        else:
            return {"ok": False, "code": 0, "reason": "unknown-action"}

        method, path, disallow_key = _CMD_ENDPOINTS[key]
        if (ctx.get("disallows") or {}).get(disallow_key):
            return {"ok": False, "code": 403, "reason": "disallowed:" + disallow_key}
        params = {}
        if key == "seek":
            params["position_ms"] = str(max(0, int(pos_ms)))
        if ctx.get("device_id"):
            params["device_id"] = ctx["device_id"]
        if params:
            path += "?" + urllib.parse.urlencode(params)
        code, _, _ = spotify_api(method, path, token_data, client_secret, timeout=3.0)
        ok = code in (200, 202, 204)
        if ok:
            # The player state changed, so the cached `disallows` (e.g. resuming=True while
            # playing) no longer applies; the next poll refreshes it.
            ctx["disallows"] = {}
            if key in ("play", "pause"):
                ctx["is_playing"] = (key == "play")
        return {"ok": ok, "code": int(code or 0), "reason": "" if ok else f"http-{code}"}
    except Exception as exc:
        return {"ok": False, "code": 0, "reason": str(exc)[:120]}


def _handle_cmd(raw: str, token_data: dict, client_secret: str, ctx: dict):
    """Returns (action, result-or-None). Transport actions always produce a result."""
    try:
        obj = json.loads(raw)
    except Exception:
        return "", None
    if obj.get("type") != "cmd":
        return "", None
    action = str(obj.get("action", ""))
    if action in ("play-pause", "next", "previous", "seek"):
        return action, exec_player_cmd(action, int(obj.get("posMs", 0) or 0), token_data, client_secret, ctx)
    return action, None


def main() -> int:
    if len(sys.argv) < 2:
        return 1
    mode = sys.argv[1]
    if mode == "--status":
        cid = sys.argv[2] if len(sys.argv) > 2 else ""
        print("AUTHORIZED" if load_token(cid) else "UNAUTHORIZED", flush=True)
        return 0
    if mode == "--auth":
        cid = sys.argv[2] if len(sys.argv) > 2 else ""
        sec = sys.argv[3] if len(sys.argv) > 3 else ""
        red = sys.argv[4] if len(sys.argv) > 4 else "http://127.0.0.1:8898/login"
        return run_oauth(cid, sec, red)
    ws_url = sys.argv[1]
    cid = sys.argv[2] if len(sys.argv) > 2 else ""
    sec = sys.argv[3] if len(sys.argv) > 3 else ""
    store_dir = sys.argv[4] if len(sys.argv) > 4 else ""
    return run_bridge(ws_url, cid, sec, store_dir)


if __name__ == "__main__":
    sys.exit(main())
