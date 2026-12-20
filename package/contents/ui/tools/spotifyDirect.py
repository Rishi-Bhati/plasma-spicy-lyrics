#!/usr/bin/env python3
import base64
import hashlib
import http.server
import json
import os
import queue
import secrets
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import threading
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lyricsFetch as fetch  # noqa: E402
from wsClient import SimpleWS  # noqa: E402

DATA_DIR = Path.home() / ".local" / "share" / "plasma-spicy-lyrics"
TOKEN_FILE = DATA_DIR / "spotify_token.json"
SCOPES = "user-read-playback-state user-read-currently-playing user-modify-playback-state user-read-playback-position"
USER_AGENT = fetch.USER_AGENT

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


# ---- Lyrics -------------------------------------------------------------------

class LyricJob:
    """Looks up one track in the background. Messages (see lyricsFetch.get_lyrics) end up in
    `messages`; a newer track cancels it."""

    def __init__(self, track_id: str, song: "fetch.Song", store_dir: str, force=False, skip=()):
        self.track_id = track_id
        self.messages = queue.Queue()
        self.final = False
        self.cancelled = False
        threading.Thread(target=self._run, args=(song, store_dir, force, skip), daemon=True).start()

    def _run(self, song, store_dir, force, skip):
        try:
            fetch.get_lyrics(song, self.messages.put, store_dir, force, skip,
                             cancelled=lambda: self.cancelled or g_stop)
        except Exception:
            self.messages.put({"status": "missing", "final": True})

    def drain(self):
        out = []
        while True:
            try:
                out.append(self.messages.get_nowait())
            except queue.Empty:
                return out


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


def _song(item: dict) -> "fetch.Song":
    title, artists, album, dur_ms = _track_meta(item)
    return fetch.Song(title, artists, album, dur_ms, f"spotify:track:{item.get('id') or ''}")


def _prefetch_worker(token_data: dict, client_secret: str, current_sp_id: str, not_found_ids: set, store_dir: str):
    """Saves lyrics for the next two songs in the queue, so they are there when the songs start."""
    try:
        code, qdata, _ = spotify_api("GET", "/v1/me/player/queue", token_data, client_secret)
        if code != 200 or not qdata:
            return
        targets = {}
        for item in qdata.get("queue") or []:
            if isinstance(item, dict) and item.get("type") == "track" and item.get("id") not in (None, "", current_sp_id):
                targets.setdefault(item["id"], item)
            if len(targets) >= 2:
                break
        for qid, item in targets.items():
            if g_stop:
                return
            if qid in not_found_ids:
                continue
            got = []
            fetch.get_lyrics(_song(item), got.append, store_dir, cancelled=lambda: g_stop)
            if got and got[-1]["status"] == "missing":
                not_found_ids.add(qid)
    except Exception:
        pass


def _empty_tick(**extra):
    msg = {"type": "spotify_tick", "source": "spotify", "authNeeded": False, "id": "", "alt": ""}
    msg.update(extra)
    return json.dumps(msg)


class Track:
    """What is playing, as last reported by the Web API."""

    def __init__(self, item, sp_id):
        self.item = item
        self.sp_id = sp_id
        self.id = f"spotify-direct-{sp_id}"
        self.title, self.artists, self.album, self.dur_ms = _track_meta(item)
        self.lines = []
        self.lyrics = {}          # last message about them, without the lines
        self.lines_sent = False
        self.job = None
        self.skip = []            # sources the user rejected with Retry

    def start_lyrics(self, store_dir, force=False):
        if self.job:
            self.job.cancelled = True
        # Retry on the saved copy re-fetches it from every source (and overwrites the save);
        # Retry on a fresh answer turns that source down and tries the next one.
        if force and self.lyrics.get("provider") and self.lyrics.get("origin") not in ("store", "file"):
            self.skip.append(self.lyrics["provider"])
        self.job = LyricJob(self.id, _song(self.item), store_dir, force, list(self.skip)) if self.sp_id else None

    def update(self) -> bool:
        """Takes in news from the lyric job. True if the widget should hear about it."""
        news = self.job.drain() if self.job else []
        for m in news:
            if m["status"] == "found":
                if m["lines"] is not self.lines:
                    self.lines, self.lines_sent = m["lines"], False
                self.lyrics = {k: v for k, v in m.items() if k != "lines"}
                if m["final"] and m.get("provider") in self.skip:
                    self.skip = []  # been through all of them: start over next time
            elif not self.lines:
                self.lyrics = m
            if m["final"]:
                self.job = None
        return bool(news)


def run_bridge(ws_url: str, client_id: str, client_secret: str, store_dir: str = "") -> int:
    ws = SimpleWS(ws_url, lambda: g_stop)
    ws.send_text(json.dumps({"type": "hello", "source": "spotify", "pid": os.getpid(), "key": ws.key}))

    track = None
    not_found_ids = set()
    last_queue_check = 0.0
    prefetch = None
    retry_until = 0.0
    fail_count = 0
    ctx = {"is_playing": None, "device_id": "", "disallows": {}}
    standby = False  # the widget follows a player on this machine; only look ahead in the queue

    def forget_track():
        nonlocal track
        if track and track.job:
            track.job.cancelled = True
        track = None
        ctx["is_playing"] = None

    def handle_messages(msgs, token_data):
        """Process commands; returns the last meaningful action."""
        nonlocal standby
        last = ""
        for raw in msgs:
            action, result = _handle_cmd(raw, token_data, client_secret, ctx)
            if result is not None:
                ws.send_text(json.dumps(dict(result, type="cmd_result", source="spotify", action=action)))
            if action in ("standby", "active"):
                standby = action == "standby"
            last = action or last
        return last

    def send_track(device, is_playing, prog_ms):
        images = (track.item.get("album") or {}).get("images") or []
        artist = track.artists[0] if track.artists else ""
        if track.lines:
            alt = "lyric" if is_playing else "paused"
        else:
            alt = "getting" if track.job else "no_lyric"
        payload = {
            "type": "spotify_tick",
            "source": "spotify",
            "authNeeded": False,
            "id": track.id,
            "player": "spotify-direct",
            "alt": alt,
            "busy": track.job is not None and bool(track.skip),
            "offline": track.lyrics.get("status") == "offline",
            "percentage": int(round((prog_ms * 100.0) / track.dur_ms)) if track.dur_ms > 0 else 0,
            "fromStore": track.lyrics.get("origin") in ("store", "file"),
            "provider": track.lyrics.get("provider", ""),
            "text": f"{artist} - {track.title}" if artist else track.title,
            "info": {
                "player": "spotify-direct",
                "id": track.id,
                "spotifyId": track.sp_id,
                "title": track.title,
                "artist": artist,
                "artists": track.artists,
                "album": track.album,
                "cover": images[0].get("url", "") if images else "",
                "url": track.item.get("uri") or "",
                "device": device.get("name") or "",
                "status": "Playing" if is_playing else "Paused",
                "position": int(prog_ms * 1_000_000),
                "length": track.dur_ms * 1_000_000,
            },
        }
        if "offsetMs" in track.lyrics:
            payload["offsetMs"] = track.lyrics["offsetMs"]
        if track.lines and not track.lines_sent:
            payload["lines"] = track.lines
            track.lines_sent = True
        ws.send_text(json.dumps(payload))

    try:
        while not g_stop:
            token_data = load_token(client_id)
            if not token_data:
                forget_track()
                ws.send_text(_empty_tick(authNeeded=True))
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
                    forget_track()
                    ws.send_text(_empty_tick(offline=True))
                handle_messages(ws.poll_messages(2.5), token_data)
                continue
            fail_count = 0
            t1 = time.monotonic()

            if code == 429:
                try:
                    wait_s = int(hdrs.get("Retry-After") or 5)
                except ValueError:
                    wait_s = 5
                retry_until = time.monotonic() + max(5, wait_s)
                continue

            if code != 200 or not state or not state.get("item") or state.get("currently_playing_type") != "track":
                if code >= 500:  # a hiccup on their side says nothing about what is playing
                    handle_messages(ws.poll_messages(2.0), token_data)
                    continue
                forget_track()
                ctx["device_id"] = ""
                ws.send_text(_empty_tick())
                handle_messages(ws.poll_messages(3.0), token_data)
                continue

            item = state["item"]
            sp_id = item.get("id") or ""
            is_playing = bool(state.get("is_playing"))
            # progress_ms was true about half a round trip before the answer arrived.
            prog_ms = int(state.get("progress_ms") or 0) + (int((t1 - t0) * 500) if is_playing else 0)
            device = state.get("device") or {}
            ctx["is_playing"] = is_playing
            ctx["device_id"] = device.get("id") or ""
            ctx["disallows"] = (state.get("actions") or {}).get("disallows") or {}

            changed = track is None or track.sp_id != sp_id or (not sp_id and track.title != item.get("name"))
            if changed:
                forget_track()
                ctx["is_playing"] = is_playing
                track = Track(item, sp_id)
            if not standby and not track.job and not track.lyrics and sp_id not in not_found_ids:
                track.start_lyrics(store_dir)
                time.sleep(0.03)  # a saved copy is there by now
            track.update()

            now_q = time.monotonic()
            if sp_id and (changed or (is_playing and now_q - last_queue_check > 20.0)) \
                    and (prefetch is None or not prefetch.is_alive()):
                last_queue_check = now_q
                prefetch = threading.Thread(target=_prefetch_worker, daemon=True,
                                            args=(token_data, client_secret, sp_id, not_found_ids, store_dir))
                prefetch.start()

            send_track(device, is_playing, prog_ms)

            if standby:
                poll_wait = 8.0
            elif is_playing and track.dur_ms > 0 and (track.dur_ms - prog_ms) <= 2200:
                poll_wait = 0.55
            elif is_playing:
                poll_wait = 1.2
            else:
                poll_wait = 3.0

            # Until the next poll: run commands, and pass lyrics on the moment they are found.
            next_poll = time.monotonic() + poll_wait
            while not g_stop:
                rem = next_poll - time.monotonic()
                if rem <= 0:
                    break
                action = handle_messages(ws.poll_messages(min(rem, 0.1) if track.job else rem), token_data)
                if action == "retry" and sp_id:
                    not_found_ids.discard(sp_id)
                    track.start_lyrics(store_dir, force=True)
                elif action in ("play-pause", "play", "pause", "next", "previous", "seek"):
                    time.sleep(0.15)
                    break
                elif action in ("poll", "active"):
                    break
                if track.update() or action == "retry":
                    if track.lyrics.get("status") == "missing":
                        not_found_ids.add(sp_id)
                    send_track(device, is_playing, prog_ms + ((time.monotonic() - t1) * 1000 if is_playing else 0))
    finally:
        forget_track()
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
        elif action in ("play", "pause", "next", "previous", "seek"):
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
    if action in ("play-pause", "play", "pause", "next", "previous", "seek"):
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
