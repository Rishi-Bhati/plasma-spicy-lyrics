#!/usr/bin/env python3
"""Karaoke: takes the vocals out of the playing song, live.

The player's stream is moved into a silent sink, read back from that sink's monitor,
separated and played on the sink the player was on, so its own chain (Spotifast's
sink, effects, the output picked in the mixer) stays as it was.

Engines:
  demucs  HT-Demucs on the GPU. A 7.8 s window rolls along the song; each step emits
          a block from a little before the end (LOOKAHEAD samples), where the model has
          already heard what comes next. Instrumental = mix - vocals.
  center  Removes what is identical in both channels (usually the lead vocal). No
          dependencies, no delay, rougher.

The audio arrives this many seconds late, so the widget shows the lyrics that much
later. The daemon reports the delay it measures while running.

Usage:
  karaoke.py [ws-url] [--match spotify] [--engine auto|demucs|center] [--block-ms 250]
  karaoke.py --cleanup      undo the routing left behind by a crashed run
  karaoke.py --check        print which engines work here (JSON)

Torch and demucs are only needed for the demucs engine: run this script with the Python
of a venv that has them (the widget setting "Karaoke Python").
"""
import argparse
import json
import os
import queue
import signal
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

RATE = 44100
CHANNELS = 2
FRAME_BYTES = 4 * CHANNELS  # float32 stereo
SINK_NAME = "spicy_lyrics_karaoke"
CLIENT_NAME = "Spicy Lyrics Karaoke"
LOOKAHEAD = 4096  # samples of future context each emitted block has (93 ms)
STATE_FILE = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"),
                          "spicy-lyrics", "karaoke-routing.json")

g_stop = threading.Event()


def log(*a):
    print("karaoke:", *a, file=sys.stderr, flush=True)


# ---- PipeWire / PulseAudio routing --------------------------------------------------------

def pactl(*args, check=True):
    r = subprocess.run(["pactl", *args], capture_output=True, text=True, timeout=10)
    if check and r.returncode != 0:
        raise RuntimeError("pactl %s: %s" % (" ".join(args), r.stderr.strip() or r.returncode))
    return r.stdout


def pactl_json(kind):
    try:
        return json.loads(pactl("-f", "json", "list", kind) or "[]")
    except (ValueError, RuntimeError):
        return []


def sink_names():
    return {s["index"]: s["name"] for s in pactl_json("sinks")}


def is_target(stream, words):
    p = stream.get("properties", {})
    if p.get("application.name") == CLIENT_NAME:
        return False
    hay = " ".join(str(p.get(k, "")) for k in
                   ("application.name", "application.process.binary", "media.name",
                    "application.id")).lower()
    return any(w in hay for w in words)


def find_targets(words):
    """The streams to move. A player that pins its stream (node.dont-move, e.g. Spotifast
    playing into its own filter sink) is followed to that filter's output stream."""
    streams = pactl_json("sink-inputs")
    sinks = {s["index"]: s for s in pactl_json("sinks")}
    out = []
    for s in streams:
        if not is_target(s, words):
            continue
        if str(s.get("properties", {}).get("node.dont-move", "")).lower() != "true":
            out.append(s)
            continue
        sink = sinks.get(s.get("sink"), {})
        sp = sink.get("properties", {})
        group = sp.get("node.link-group") or sp.get("node.group") or ""
        for f in streams:
            fp = f.get("properties", {})
            if f is s or str(fp.get("node.dont-move", "")).lower() == "true":
                continue
            if (group and fp.get("node.group") == group) or fp.get("node.name") == sink.get("name", "") + ".output":
                out.append(f)
    seen, uniq = set(), []
    for s in out:
        if s["index"] not in seen:
            seen.add(s["index"])
            uniq.append(s)
    return uniq


def load_state():
    try:
        with open(STATE_FILE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_state(state):
    os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
    os.replace(tmp, STATE_FILE)


def our_modules():
    out = []  # the JSON listing has no module index, the short one does
    for row in pactl("list", "modules", "short", check=False).splitlines():
        cols = row.split("\t")
        if len(cols) > 2 and cols[1] == "module-null-sink" and ("sink_name=" + SINK_NAME) in cols[2]:
            out.append(cols[0])
    return out


def default_sink():
    name = pactl("get-default-sink", check=False).strip()
    return "" if name == SINK_NAME else name


def pinned_ids():
    """PipeWire node ids that have an output chosen for them (pactl move / the mixer)."""
    out = set()
    try:
        r = subprocess.run(["pw-metadata", "-n", "default"], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return out
    for line in r.stdout.splitlines():
        if "key:'target.object'" in line or "key:'target.node'" in line:
            try:
                node = line.split("id:", 1)[1].split()[0]
                value = line.split("value:'", 1)[1].split("'", 1)[0]
            except IndexError:
                continue
            if value not in ("", "-1"):
                out.add(node)
    return out


def unpin(node_id):
    """Lets a stream follow the default output again (a move pins it to one device)."""
    for key in ("target.object", "target.node"):
        subprocess.run(["pw-metadata", "-n", "default", "-d", str(node_id), key],
                       capture_output=True, timeout=5)


def cleanup(state=None):
    """Puts every stream on our sink back where it came from and removes the sink."""
    state = state if state is not None else load_state()
    names = sink_names()
    ours = [i for i, n in names.items() if n == SINK_NAME]
    follow = state.get("follow", True)
    back = "" if follow else (state.get("output") or "")
    if back not in names.values():
        back, follow = "", True
    for idx in our_modules():  # streams on it fall back to the default output by themselves
        if back:
            for s in pactl_json("sink-inputs"):
                if s.get("sink") in ours:
                    pactl("move-sink-input", str(s["index"]), back, check=False)
        pactl("unload-module", str(idx), check=False)
    if follow:
        for node in state.get("moved", []):
            unpin(node)
    try:
        os.remove(STATE_FILE)
    except OSError:
        pass


class Router:
    """Keeps the player's streams in our silent sink while karaoke is on."""

    def __init__(self, words):
        self.words = words
        self.output = ""     # sink the instrumental goes to
        self.follow = True   # ...or wherever the default output is (it can change while on)
        self.moved = []      # node ids we moved, to unpin again afterwards
        self.module = None

    def setup(self, waiting):
        cleanup()  # a previous run may have died without undoing its routing
        targets = find_targets(self.words)
        if not targets:
            waiting()
        while not targets and not g_stop.wait(1.0):  # the player has no stream until it plays
            targets = find_targets(self.words)
        if not targets:
            return ""
        names = sink_names()
        # The busiest one if several (e.g. a paused tab next to the real player).
        targets.sort(key=lambda s: (s.get("corked", False), -s["index"]))
        first = targets[0]
        self.output = names.get(first["sink"], "")
        node = str(first.get("properties", {}).get("object.id", ""))
        # A stream nobody picked an output for follows the default; so does the instrumental.
        self.follow = (not self.output or self.output == SINK_NAME or node not in pinned_ids())
        if self.follow:
            self.output = default_sink()
        self.save()
        # Hidden, and never chosen as the default output.
        self.module = pactl("load-module", "module-null-sink", "sink_name=" + SINK_NAME,
                            "rate=%d" % RATE, "channels=%d" % CHANNELS, "format=float32le",
                            'sink_properties=device.description="Spicy Lyrics Karaoke"'
                            " node.hidden=true priority.session=0 priority.driver=0"
                            " device.class=filter").strip()
        self.capture()
        return self.output

    def capture(self):
        """Moves any matching stream (new ones appear on track changes) into our sink."""
        names = sink_names()
        for s in find_targets(self.words):
            if names.get(s["sink"]) != SINK_NAME:
                pactl("move-sink-input", str(s["index"]), SINK_NAME, check=False)
                node = str(s.get("properties", {}).get("object.id", ""))
                if node and node not in self.moved:
                    self.moved.append(node)
                    self.save()

    def save(self):
        save_state({"output": self.output, "follow": self.follow, "moved": self.moved})

    def teardown(self):
        try:
            cleanup({"output": self.output, "follow": self.follow, "moved": self.moved})
        except Exception as e:  # noqa: BLE001 - best effort while exiting
            log("cleanup failed:", e)


def stream_latency_us(kind, client):
    """Server-side latency of our own capture or playback stream, in microseconds."""
    for s in pactl_json(kind):
        if s.get("properties", {}).get("application.name") == client:
            lat = s.get("buffer_latency_usec", 0) or 0
            lat += s.get("sink_latency_usec", 0) or s.get("source_latency_usec", 0) or 0
            return float(lat)
    return 0.0


# ---- Engines --------------------------------------------------------------------------------

class CenterEngine:
    name = "center"
    lookahead = 0
    block = 1024

    def process(self, mix):  # mix: (frames, 2) float32 numpy
        side = (mix[:, 0] - mix[:, 1]) * 0.5
        out = mix.copy()
        out[:, 0] = side
        out[:, 1] = side
        return out


class DemucsEngine:
    lookahead = LOOKAHEAD

    def __init__(self, block, device):
        import numpy as np
        import torch
        from demucs.pretrained import get_model

        self.np, self.torch = np, torch
        model = get_model("htdemucs")
        model = getattr(model, "models", [model])[0]  # one model, not a bag
        self.model = model.to(device).eval()
        self.device = device
        self.vocals = list(model.sources).index("vocals")
        self.length = int(float(model.segment) * RATE)  # 7.8 s
        self.block = block
        self.ring = torch.zeros(CHANNELS, self.length, device=device)
        self.name = "demucs-" + str(device).split(":")[0]
        self.passMs = 0.0

    def process(self, mix):
        torch = self.torch
        t0 = time.monotonic()
        new = torch.from_numpy(mix.T.copy()).to(self.device)
        b = new.shape[1]
        self.ring = torch.cat([self.ring[:, b:], new], dim=1)
        lo, hi = self.length - self.lookahead - b, self.length - self.lookahead
        part = self.ring[:, lo:hi]
        ref = self.ring.mean(0)
        std = ref.std()
        if float(std) < 1e-5:  # silence (paused): nothing to take out
            out = part
        else:
            mean = ref.mean()
            with torch.inference_mode():
                sep = self.model(((self.ring - mean) / std)[None])[0, self.vocals]
            vocals = sep[:, lo:hi] * std + mean
            out = part - vocals
        res = out.T.contiguous().cpu().numpy()
        ms = (time.monotonic() - t0) * 1000
        self.lastMs = ms
        self.passMs = ms if self.passMs == 0 else self.passMs * 0.9 + ms * 0.1
        return res


def check_engines():
    info = {"center": True, "demucs": False, "cuda": False, "error": ""}
    try:
        import torch  # noqa: F401
        import demucs  # noqa: F401
        info["demucs"] = True
        info["cuda"] = bool(torch.cuda.is_available())
    except Exception as e:  # noqa: BLE001
        info["error"] = "%s: %s" % (type(e).__name__, e)
    return info


def make_engine(kind, block_ms):
    if kind in ("auto", "demucs"):
        info = check_engines()
        if info["demucs"] and (info["cuda"] or kind == "demucs"):
            device = "cuda" if info["cuda"] else "cpu"
            block = int(RATE * block_ms / 1000)
            eng = DemucsEngine(block, device)
            # The first passes are slow (kernel selection); time a warm one.
            import numpy as np
            noise = np.random.default_rng(0).standard_normal((block, CHANNELS)).astype(np.float32) * 0.1
            for _ in range(4):
                eng.process(noise)
            eng.passMs = eng.lastMs
            eng.ring.zero_()
            if eng.passMs > block_ms * 0.85 and kind == "auto":
                log("GPU too slow for %d ms blocks (%.0f ms a pass), using center" % (block_ms, eng.passMs))
                return CenterEngine()
            return eng
        if kind == "demucs":
            raise RuntimeError("demucs is not available: " + (info["error"] or "no GPU"))
    return CenterEngine()


# ---- Pipeline -------------------------------------------------------------------------------

class Pipeline:
    """parec -> blocks -> engine -> jitter buffer -> pacat.

    pacat takes audio exactly as fast as it plays, so the writer thread is the clock. It
    plays silence until `target` frames are queued, and again after running dry (pause,
    seek), so blocks that arrive in bursts still play back without gaps and the delay
    stays the same."""

    CHUNK = 1024           # frames per write
    OUT_MS = 70            # pacat and the sink, measured end to end against the speaker
    IN_MS = 20             # parec --latency-msec

    def __init__(self, engine, output, follow=False):
        import numpy as np
        self.np = np
        self.engine = engine
        self.output = output
        self.read_total = 0     # frames captured
        self.used_total = 0     # frames handed to the engine
        self.inq = queue.Queue()
        self.fifo = bytearray()
        self.lock = threading.Lock()
        pass_s = getattr(engine, "passMs", 0) / 1000
        block_s = engine.block / RATE
        # A block lands every block_s; between two the fifo must not run dry, plus some
        # slack for a slower pass.
        self.target = int(RATE * (block_s + max(0.08, pass_s * 0.5))) if engine.lookahead else self.CHUNK * 2
        self.inflight = []      # frames between capture and pacat, sampled on every write
        self.dry = 0
        self.rec = subprocess.Popen(
            ["parec", "--raw", "-d", SINK_NAME + ".monitor", "--rate=%d" % RATE,
             "--channels=%d" % CHANNELS, "--format=float32le", "--latency-msec=%d" % self.IN_MS,
             "--client-name=" + CLIENT_NAME, "--stream-name=capture"],
            stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
        self.play = subprocess.Popen(
            ["pacat", "--raw", "--playback"] + ([] if follow else ["-d", output]) + ["--rate=%d" % RATE,
             "--channels=%d" % CHANNELS, "--format=float32le", "--latency-msec=60",
             "--client-name=" + CLIENT_NAME, "--stream-name=instrumental"],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
        try:  # keep the pipe to pacat tiny so audio waits in the fifo, where it is counted
            import fcntl
            fcntl.fcntl(self.play.stdin.fileno(), 1031, 4096)  # F_SETPIPE_SZ
        except OSError:
            pass
        self.threads = [threading.Thread(target=self.reader, daemon=True),
                        threading.Thread(target=self.writer, daemon=True)]

    def reader(self):
        chunk = 1024 * FRAME_BYTES
        f = self.rec.stdout
        while not g_stop.is_set():
            data = f.read(chunk)
            if not data:
                break
            self.read_total += len(data) // FRAME_BYTES
            self.inq.put(data)
        g_stop.set()

    def writer(self):
        f = self.play.stdin
        size = self.CHUNK * FRAME_BYTES
        silence = b"\0" * size
        buffering = True
        while not g_stop.is_set():
            with self.lock:
                level = len(self.fifo) // FRAME_BYTES
                if buffering and level >= self.target:
                    buffering = False
                if not buffering and level >= self.CHUNK:
                    data = bytes(self.fifo[:size])
                    del self.fifo[:size]
                else:
                    if not buffering:
                        self.dry += 1
                    buffering = True
                    data = silence
                if not buffering:
                    self.inflight.append(level + self.read_total - self.used_total)
            try:
                f.write(data)
                f.flush()
            except (BrokenPipeError, ValueError, OSError):
                break
        g_stop.set()

    def delay_ms(self):
        with self.lock:
            s, self.inflight = self.inflight, []
        if not s:
            return None
        frames = sum(s) / len(s) + self.engine.lookahead
        return frames / RATE * 1000 + self.OUT_MS + self.IN_MS

    def run(self, report):
        np = self.np
        block = self.engine.block
        for t in self.threads:
            t.start()
        pending = bytearray()
        need = block * FRAME_BYTES
        last_report = time.monotonic()
        while not g_stop.is_set():
            try:
                pending += self.inq.get(timeout=0.5)
            except queue.Empty:
                pass
            while len(pending) >= need:
                mix = np.frombuffer(bytes(pending[:need]), dtype=np.float32).reshape(-1, CHANNELS)
                del pending[:need]
                out = self.engine.process(mix).astype(np.float32).tobytes()
                self.used_total += block
                with self.lock:
                    self.fifo += out
            now = time.monotonic()
            if now - last_report > 2.0:
                last_report = now
                report(self.delay_ms(), getattr(self.engine, "passMs", 0), self.dry)

    def close(self):
        for p in (self.rec, self.play):
            try:
                p.terminate()
                p.wait(timeout=2)
            except Exception:  # noqa: BLE001
                p.kill()


# ---- Main -----------------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("url", nargs="?", default="")
    ap.add_argument("--match", default="spotify")
    ap.add_argument("--engine", default="auto", choices=["auto", "demucs", "center"])
    ap.add_argument("--block-ms", type=int, default=250)
    ap.add_argument("--cleanup", action="store_true")
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()

    if args.check:
        print(json.dumps(check_engines()))
        return 0
    if args.cleanup:
        cleanup()
        return 0

    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, lambda *_: g_stop.set())

    ws = None
    ws_lock = threading.Lock()
    if args.url:
        from wsClient import SimpleWS
        ws = SimpleWS(args.url, g_stop.is_set)
        ws.send_text(json.dumps({"type": "karaoke_hello", "pid": os.getpid(), "key": ws.key}))

        def watch_ws():  # the widget went away: stop and undo the routing
            try:
                while not g_stop.is_set():
                    ws.poll_messages(1.0)
            except Exception:  # noqa: BLE001
                pass
            g_stop.set()
        threading.Thread(target=watch_ws, daemon=True).start()

    def send(state, **extra):
        msg = dict(type="karaoke", state=state, **extra)
        if ws:
            with ws_lock:
                try:
                    ws.send_text(json.dumps(msg))
                except Exception:  # noqa: BLE001
                    g_stop.set()
        else:
            print(json.dumps(msg), flush=True)

    router = Router([w.strip().lower() for w in args.match.split(",") if w.strip()])
    pipe = None
    try:
        send("loading", engine=args.engine)
        engine = make_engine(args.engine, args.block_ms)
        if g_stop.is_set():
            return 0
        output = router.setup(lambda: send("waiting", engine=engine.name))
        if not output:
            return 0
        pipe = Pipeline(engine, output, router.follow)
        log("engine %s, playing on %s" % (engine.name, "the default output" if router.follow else output))

        def report(delay_ms, pass_ms, dry):
            router.capture()
            if delay_ms is None:  # nothing playing through yet
                delay_ms = (engine.lookahead + pipe.target) / RATE * 1000 + pipe.OUT_MS + pipe.IN_MS
            send("running", engine=engine.name, delayMs=round(delay_ms), passMs=round(pass_ms),
                 dropouts=dry, output=output)
        report(None, getattr(engine, "passMs", 0), 0)
        pipe.run(report)
        return 0
    except Exception as e:  # noqa: BLE001
        log("error:", e)
        send("error", message=str(e))
        return 1
    finally:
        g_stop.set()
        if pipe:
            pipe.close()
        router.teardown()
        send("stopped")


if __name__ == "__main__":
    sys.exit(main())
