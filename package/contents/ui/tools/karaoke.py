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
import math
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
DIP_OUT_FRAMES = 3072    # ~70 ms cosine fade-out of dry pass-through to silence
DIP_IN_FRAMES = 2048     # ~46 ms sine fade-in of separated instrumental from silence
XFADE_OUT_FRAMES = 8192  # ~186 ms equal-power fade-out when turning karaoke off
RAMP_IN_FRAMES = 512     # ~12 ms micro-fade-in from silence to avoid clicks
DRAIN_CHUNKS = 3         # ~70 ms of trailing silence so pacat drains cleanly before exit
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


def parse_volume(stream):
    """Per-channel raw PulseAudio volume values, or None if muted/unavailable."""
    if stream.get("mute"):
        return None
    vol = stream.get("volume")
    if isinstance(vol, dict) and vol:
        vals = [int(ch["value"]) for ch in vol.values() if isinstance(ch, dict) and "value" in ch]
        if vals and max(vals) > 0:
            return vals
    return None


def set_stream_volume(index, values):
    pactl("set-sink-input-volume", str(index), *[str(max(0, int(v))) for v in values], check=False)


def resolve_restore_sink(state, names):
    """Returns (dest_sink_name, should_unpin) for moving streams off SINK_NAME."""
    follow = state.get("follow", True)
    saved = state.get("output") or ""
    if not follow and saved and saved != SINK_NAME and saved in names.values():
        return saved, False
    # Following the default output (or the pinned sink vanished): prefer the default
    # from before our sink existed, then the current default (default_sink() is ""
    # when ours somehow became default), then any real sink that isn't a filter.
    prev = state.get("prev_default") or ""
    if prev and prev != SINK_NAME and prev in names.values():
        return prev, True
    dest = default_sink()
    if dest and dest in names.values():
        return dest, True
    for n in names.values():
        if n != SINK_NAME and not n.startswith("spotifast"):
            return n, True
    return "", True


def cleanup(state=None):
    """Puts every stream on our sink back where it came from and removes the sink."""
    state = state if state is not None else load_state()
    names = sink_names()
    ours = [i for i, n in names.items() if n == SINK_NAME]
    dest, should_unpin = resolve_restore_sink(state, names)
    unpin_nodes = list(state.get("moved", []))

    # Move streams off SINK_NAME *before* unloading the module: unloading a sink while a
    # stream is still attached and pinned to it can make PipeWire cork or stop playback.
    if ours:
        for s in pactl_json("sink-inputs"):
            if s.get("properties", {}).get("application.name") == CLIENT_NAME:
                continue
            if s.get("sink") in ours:
                if dest:
                    pactl("move-sink-input", str(s["index"]), dest, check=False)
                node = str(s.get("properties", {}).get("object.id", ""))
                if node and node not in unpin_nodes:
                    unpin_nodes.append(node)

    # Restore any stream volumes saved before an interrupted fade-in.
    for idx_str, vals in (state.get("volumes") or {}).items():
        if vals:
            set_stream_volume(idx_str, vals)

    if should_unpin:
        for node in unpin_nodes:
            unpin(node)

    # Never leave our silent sink as the default output behind us.
    if pactl("get-default-sink", check=False).strip() == SINK_NAME and dest:
        pactl("set-default-sink", dest, check=False)

    for idx in our_modules():
        pactl("unload-module", str(idx), check=False)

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
        self.prev_default = ""  # default output before our sink existed (to restore if needed)
        self.moved = []      # node ids we moved, to unpin again afterwards
        self.volumes = {}    # str(sink_input_index) -> orig per-channel volumes during fade-in
        self.module = None

    def setup_sink(self, waiting):
        """Finds the player, chooses the output sink, and creates our null sink without
        moving the player's stream yet so audio stays live while parec/pacat start."""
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
        self.prev_default = default_sink()
        self.output = names.get(first["sink"], "")
        node = str(first.get("properties", {}).get("object.id", ""))
        # A stream nobody picked an output for follows the default; so does the instrumental.
        self.follow = (not self.output or self.output == SINK_NAME or node not in pinned_ids())
        if self.follow:
            self.output = self.prev_default
        if not self.output or self.output == SINK_NAME:
            self.output = next((n for n in names.values()
                                if n != SINK_NAME and not n.startswith("spotifast")), "")
        self.save()
        # Hidden, and never chosen as the default output.
        self.module = pactl("load-module", "module-null-sink", "sink_name=" + SINK_NAME,
                            "rate=%d" % RATE, "channels=%d" % CHANNELS, "format=float32le",
                            'sink_properties=device.description="Spicy Lyrics Karaoke"'
                            " node.hidden=true priority.session=0 priority.driver=0"
                            " device.class=filter").strip()
        # Creating the sink can still make it the default (e.g. the previous default
        # device just went away); put the real output back so nothing plays into it.
        if pactl("get-default-sink", check=False).strip() == SINK_NAME and self.prev_default:
            pactl("set-default-sink", self.prev_default, check=False)
        return self.output

    def guard_default(self):
        """If our silent sink became the default output (e.g. the real default device
        disconnected mid-session), restore a real output so pacat's follow-default
        stream doesn't end up playing into silence."""
        if pactl("get-default-sink", check=False).strip() != SINK_NAME:
            return
        names = sink_names()
        dest = self.prev_default if self.prev_default in names.values() else ""
        if not dest and self.output in names.values() and self.output != SINK_NAME:
            dest = self.output
        if not dest:
            dest = next((n for n in names.values()
                         if n != SINK_NAME and not n.startswith("spotifast")), "")
        if dest:
            pactl("set-default-sink", dest, check=False)

    def setup(self, waiting):
        output = self.setup_sink(waiting)
        if output:
            self.capture()
        return output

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

    def restore_streams(self, fade_ms=180, steps=6):
        """Moves captured streams back to the live output BEFORE unloading our sink,
        fading their volume in from 0 so the handoff from pacat has no pop or stop."""
        names = sink_names()
        ours = [i for i, n in names.items() if n == SINK_NAME]
        if not ours:
            return
        state = {"output": self.output, "follow": self.follow, "moved": self.moved,
                 "prev_default": self.prev_default}
        dest, should_unpin = resolve_restore_sink(state, names)
        if not dest:
            return

        to_restore = []
        for s in pactl_json("sink-inputs"):
            if s.get("properties", {}).get("application.name") == CLIENT_NAME:
                continue
            if s.get("sink") in ours:
                to_restore.append(s)
                node = str(s.get("properties", {}).get("object.id", ""))
                if node and node not in self.moved:
                    self.moved.append(node)

        if not to_restore:
            return

        faded = []  # list of (index, orig_vals)
        if fade_ms > 0 and steps > 0:
            for s in to_restore:
                vals = parse_volume(s)
                if vals:
                    faded.append((s["index"], vals))
                    self.volumes[str(s["index"])] = vals
            if faded:
                self.save()
                for idx, vals in faded:
                    set_stream_volume(idx, [0] * len(vals))

        try:
            for s in to_restore:
                pactl("move-sink-input", str(s["index"]), dest, check=False)
            if should_unpin:
                for node in list(self.moved):
                    unpin(node)
            if faded:
                step_s = (fade_ms / 1000.0) / steps
                for step in range(1, steps + 1):
                    time.sleep(step_s)
                    gain = math.sin((step / steps) * (math.pi * 0.5))
                    for idx, vals in faded:
                        target = vals if step == steps else [round(v * gain) for v in vals]
                        set_stream_volume(idx, target)
        finally:
            if faded:
                for idx, vals in faded:
                    set_stream_volume(idx, vals)
                self.volumes.clear()
                self.save()

    def save(self):
        save_state({"output": self.output, "follow": self.follow,
                    "moved": self.moved, "volumes": self.volumes,
                    "prev_default": self.prev_default})

    def teardown(self):
        try:
            cleanup({"output": self.output, "follow": self.follow, "prev_default": self.prev_default,
                     "moved": self.moved, "volumes": self.volumes})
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
    slow_fallback = False  # set when auto mode gave up on a slow first GPU measurement

    def process(self, mix):  # mix: (frames, 2) float32 numpy
        side = (mix[:, 0] - mix[:, 1]) * 0.5
        out = mix.copy()
        out[:, 0] = side
        out[:, 1] = side
        return out


STEM_NAMES = ("vocals", "drums", "bass", "other")
ALL_STEM_NAMES = STEM_NAMES + ("guitar", "piano")  # extra stems of the 6-stem model
DEFAULT_GAINS = {"vocals": 0.0, "drums": 1.0, "bass": 1.0, "other": 1.0}  # karaoke


def mix_with_gains(part, stems, gains, std, mean):
    """Live stem mix: start from the exact mix and add (gain-1) of each stem.

    All gains at 1.0 returns `part` untouched (lossless). Vocals at 0 is exactly
    karaoke (part - vocals); muting everything else approximates acapella.
    Works on torch tensors (in the engine) and numpy arrays (in tests)."""
    out = part
    for name, stem in stems.items():
        g = gains.get(name, 1.0)
        if g != 1.0:
            out = out + (g - 1.0) * (stem * std + mean)
    return out


class DemucsEngine:
    lookahead = LOOKAHEAD

    def __init__(self, block, device, model_name="htdemucs"):
        import numpy as np
        import torch
        from demucs.pretrained import get_model

        self.np, self.torch = np, torch
        model = get_model(model_name)
        model = getattr(model, "models", [model])[0]  # one model, not a bag
        self.model = model.to(device).eval()
        self.device = device
        self.sources = list(model.sources)
        self.vocals = self.sources.index("vocals")
        self.length = int(float(model.segment) * RATE)  # 7.8 s
        self.block = block
        self.ring = torch.zeros(CHANNELS, self.length, device=device)
        self.name = "demucs-" + str(device).split(":")[0]
        self.passMs = 0.0
        self.gains = {n: (0.0 if n == "vocals" else 1.0) for n in self.sources}
        self.stem_levels = {n: 0.0 for n in self.sources}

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
            for n in self.stem_levels:
                self.stem_levels[n] = 0.0
        else:
            mean = ref.mean()
            with torch.inference_mode():
                sep = self.model(((self.ring - mean) / std)[None])[0]
            stems = {name: sep[i][:, lo:hi] for i, name in enumerate(self.sources)}
            for n, s in stems.items():
                if n in self.stem_levels:
                    self.stem_levels[n] = float(torch.sqrt(((s * std) ** 2).mean()))
            out = mix_with_gains(part, stems, self.gains, std, mean)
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
    if kind in ("auto", "demucs", "demucs6"):
        info = check_engines()
        forced = kind in ("demucs", "demucs6")
        if info["demucs"] and (info["cuda"] or forced):
            device = "cuda" if info["cuda"] else "cpu"
            block = int(RATE * block_ms / 1000)
            # demucs6: 6 stems (adds guitar + piano), slower passes than the 4-stem
            # model; the widget runs it with 500 ms blocks so it stays realtime.
            eng = DemucsEngine(block, device, "htdemucs_6s" if kind == "demucs6" else "htdemucs")
            # The first passes are slow (kernel selection, cold GPU clocks: an idle GPU
            # downclocks and early passes can run at half speed), and a single timed pass
            # can spike and wrongly fall back to center for the whole session. Keep
            # running passes until the median of the last five is fast enough (the GPU
            # ramps its clocks under sustained load), bounded by pass count and time.
            import numpy as np
            noise = np.random.default_rng(0).standard_normal((block, CHANNELS)).astype(np.float32) * 0.1
            for _ in range(2):
                eng.process(noise)
            times = []
            started = time.monotonic()
            while len(times) < 24 and time.monotonic() - started < 8.0:
                eng.process(noise)
                times.append(eng.lastMs)
                recent = sorted(times[-5:])
                eng.passMs = recent[len(recent) // 2]
                if len(times) >= 5 and eng.passMs <= block_ms * 0.85:
                    break
            eng.ring.zero_()
            if eng.passMs > block_ms * 0.85 and kind == "auto":
                log("GPU too slow for %d ms blocks (%.0f ms a pass, passes %s), using center"
                    % (block_ms, eng.passMs, [round(t) for t in times]))
                slow = CenterEngine()
                slow.slow_fallback = True
                return slow
            log("GPU warmup: median pass %.0f ms over %d passes" % (eng.passMs, len(times)))
            return eng
        if forced:
            raise RuntimeError("demucs is not available: " + (info["error"] or "no GPU"))
    return CenterEngine()


# ---- Pipeline -------------------------------------------------------------------------------

class TransitionMixer:
    """Audio state machine for smooth ON/OFF transitions and steady-state jitter buffering.

    ON: plays incoming dry audio from the null sink while the engine primes (no long
    silence gap), skips the engine's initial lookahead zeros, then performs a short dip
    (cosine fade-out of dry over DIP_OUT_FRAMES to silence, followed by a sine fade-in
    of separated instrumental over DIP_IN_FRAMES) so live dry audio and delayed wet audio
    never overlap.
    Running: plays from wet_fifo and re-primes with silence on pause/seek underruns.
    OFF: equal-power cosine fade-out over XFADE_OUT_FRAMES plus DRAIN_CHUNKS of silence
    so pacat flushes cleanly without a click."""

    def __init__(self, chunk, target, lookahead=0, np_mod=None,
                 dip_out=DIP_OUT_FRAMES, dip_in=DIP_IN_FRAMES,
                 xfade_out=XFADE_OUT_FRAMES,
                 ramp_in=RAMP_IN_FRAMES, drain_chunks=DRAIN_CHUNKS):
        if np_mod is None:
            import numpy as np_mod
        self.np = np_mod
        self.chunk = chunk
        self.target = target
        self.skip_wet = max(0, int(lookahead))
        self.dip_out = max(0, int(dip_out))
        self.dip_in = max(0, int(dip_in))
        self.xfade_out = max(1, int(xfade_out))
        self.ramp_in = max(0, int(ramp_in))
        self.drain_chunks = max(0, int(drain_chunks))
        self.mode = "priming"
        self.wet_fifo = bytearray()
        self.dry_fifo = bytearray()
        self.buffering = False
        self.dry_started = False
        self.resume_ramp = 0
        self.dip_pos = 0
        self.fade_out_pos = 0
        self.drain_left = 0
        self.dry_count = 0
        self.ready_fired = False
        self._silence = b"\0" * (chunk * FRAME_BYTES)

    def push_dry(self, data):
        if self.mode not in ("priming", "dip_out") or not data:
            return
        self.dry_fifo += data
        max_bytes = self.chunk * 6 * FRAME_BYTES
        if len(self.dry_fifo) > max_bytes:
            drop = ((len(self.dry_fifo) - max_bytes) // FRAME_BYTES) * FRAME_BYTES
            if drop > 0:
                del self.dry_fifo[:drop]

    def push_wet(self, data):
        if not data:
            return
        if self.skip_wet > 0:
            frames = len(data) // FRAME_BYTES
            drop = min(frames, self.skip_wet)
            self.skip_wet -= drop
            data = data[drop * FRAME_BYTES:]
        if data:
            self.wet_fifo += data

    def begin_fade_out(self):
        if self.mode not in ("fading_out", "done"):
            self.mode = "fading_out"
            self.fade_out_pos = 0
            self.drain_left = self.drain_chunks

    def _pop(self, buf):
        size = self.chunk * FRAME_BYTES
        if len(buf) >= size:
            data = bytes(buf[:size])
            del buf[:size]
            return data, True
        return self._silence, False

    def _apply_ramp_in(self, data, frames):
        n = min(self.chunk, frames)
        if n <= 0:
            return data
        np = self.np
        arr = np.frombuffer(data, dtype=np.float32).reshape(self.chunk, CHANNELS).copy()
        t = np.arange(n, dtype=np.float32) / float(n)
        arr[:n] *= np.sin(t * (np.pi * 0.5))[:, None]
        return arr.astype(np.float32).tobytes()

    def next_chunk(self):
        """Returns (pcm_bytes, became_ready, wet_level_or_None)."""
        np = self.np
        size = self.chunk * FRAME_BYTES
        wet_level = len(self.wet_fifo) // FRAME_BYTES
        became_ready = False

        if self.mode == "done":
            return b"", False, None

        if self.mode == "priming":
            if wet_level >= self.target:
                self.dip_pos = 0
                if self.dip_out > 0 and self.dry_started:
                    self.mode = "dip_out"
                elif self.dip_in > 0:
                    self.mode = "dip_in"
                    self.dry_fifo.clear()
                else:
                    self.mode = "running"
                    self.dry_fifo.clear()
                    if not self.ready_fired:
                        self.ready_fired = True
                        became_ready = True
            else:
                data, ok = self._pop(self.dry_fifo)
                if ok and not self.dry_started:
                    self.dry_started = True
                    data = self._apply_ramp_in(data, self.ramp_in)
                return data, False, None

        if self.mode == "dip_out":
            dry_bytes, _ = self._pop(self.dry_fifo)
            dry_arr = np.frombuffer(dry_bytes, dtype=np.float32).reshape(self.chunk, CHANNELS)
            t = np.clip((self.dip_pos + np.arange(self.chunk, dtype=np.float32)) / float(self.dip_out),
                        0.0, 1.0)
            out = dry_arr * np.cos(t * (np.pi * 0.5))[:, None]
            self.dip_pos += self.chunk
            if self.dip_pos >= self.dip_out:
                self.dip_pos = 0
                self.dry_fifo.clear()
                self.mode = "dip_in" if self.dip_in > 0 else "running"
            return out.astype(np.float32).tobytes(), False, None

        if self.mode == "dip_in":
            if not self.ready_fired:
                self.ready_fired = True
                became_ready = True
            wet_bytes, _ = self._pop(self.wet_fifo)
            wet_arr = np.frombuffer(wet_bytes, dtype=np.float32).reshape(self.chunk, CHANNELS)
            t = np.clip((self.dip_pos + np.arange(self.chunk, dtype=np.float32)) / float(self.dip_in),
                        0.0, 1.0)
            out = wet_arr * np.sin(t * (np.pi * 0.5))[:, None]
            self.dip_pos += self.chunk
            if self.dip_pos >= self.dip_in:
                self.mode = "running"
            return out.astype(np.float32).tobytes(), became_ready, wet_level

        if self.mode == "running":
            if not self.ready_fired:
                self.ready_fired = True
                became_ready = True
            if self.buffering and wet_level >= self.target:
                self.buffering = False
                self.resume_ramp = self.ramp_in
            if not self.buffering and wet_level >= self.chunk:
                data = bytes(self.wet_fifo[:size])
                del self.wet_fifo[:size]
                if self.resume_ramp > 0:
                    data = self._apply_ramp_in(data, self.resume_ramp)
                    self.resume_ramp = 0
                return data, became_ready, wet_level
            if not self.buffering:
                self.dry_count += 1
            self.buffering = True
            return self._silence, became_ready, None

        # mode == "fading_out"
        if self.fade_out_pos < self.xfade_out:
            if self.ready_fired and not self.buffering and len(self.wet_fifo) >= size:
                base, _ = self._pop(self.wet_fifo)
            else:
                base, _ = self._pop(self.dry_fifo)
            arr = np.frombuffer(base, dtype=np.float32).reshape(self.chunk, CHANNELS)
            t = np.clip((self.fade_out_pos + np.arange(self.chunk, dtype=np.float32)) / float(self.xfade_out),
                        0.0, 1.0)
            gain = np.cos(t * (np.pi * 0.5))
            out = arr * gain[:, None]
            self.fade_out_pos += self.chunk
            return out.astype(np.float32).tobytes(), False, None

        if self.drain_left > 0:
            self.drain_left -= 1
            return self._silence, False, None

        self.mode = "done"
        return b"", False, None


class Pipeline:
    """parec -> blocks -> engine -> jitter buffer -> pacat.

    pacat takes audio exactly as fast as it plays, so the writer thread is the clock. It
    passes dry audio through while priming and dips briefly into the separated audio once
    `target` frames are queued; after running dry (pause, seek) it plays silence until
    re-primed so the delay stays the same."""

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
        self.lock = threading.Lock()
        pass_s = getattr(engine, "passMs", 0) / 1000
        block_s = engine.block / RATE
        # A block lands every block_s; between two the fifo must not run dry, plus some
        # slack for a slower pass.
        self.target = int(RATE * (block_s + max(0.08, pass_s * 0.5))) if engine.lookahead else self.CHUNK * 2
        self.mixer = TransitionMixer(self.CHUNK, self.target, engine.lookahead, np)
        self.inflight = []      # frames between capture and pacat, sampled on every write
        self.ready_event = threading.Event()
        self.started = False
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
        self.reader_thread = threading.Thread(target=self.reader, daemon=True)
        self.writer_thread = threading.Thread(target=self.writer, daemon=True)

    @property
    def dry(self):
        return self.mixer.dry_count

    def start(self):
        if not self.started:
            self.started = True
            self.reader_thread.start()
            self.writer_thread.start()

    def begin_fade_out(self):
        with self.lock:
            self.mixer.begin_fade_out()

    def reader(self):
        chunk = 1024 * FRAME_BYTES
        f = self.rec.stdout
        while not g_stop.is_set():
            data = f.read(chunk)
            if not data:
                break
            frames = len(data) // FRAME_BYTES
            with self.lock:
                self.read_total += frames
                self.mixer.push_dry(data)
            self.inq.put(data)
        g_stop.set()

    def writer(self):
        f = self.play.stdin
        while True:
            with self.lock:
                data, became_ready, wet_level = self.mixer.next_chunk()
                if wet_level is not None:
                    self.inflight.append(wet_level + self.read_total - self.used_total)
            if became_ready:
                self.ready_event.set()
            if not data:
                break
            try:
                f.write(data)
                f.flush()
            except (BrokenPipeError, ValueError, OSError):
                g_stop.set()
                break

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
        self.start()
        pending = bytearray()
        need = block * FRAME_BYTES
        last_report = time.monotonic()
        reported_ready = False
        while not g_stop.is_set():
            try:
                pending += self.inq.get(timeout=0.05)
            except queue.Empty:
                pass
            while len(pending) >= need and not g_stop.is_set():
                mix = np.frombuffer(bytes(pending[:need]), dtype=np.float32).reshape(-1, CHANNELS)
                del pending[:need]
                out = self.engine.process(mix).astype(np.float32).tobytes()
                with self.lock:
                    self.used_total += block
                    self.mixer.push_wet(out)
            now = time.monotonic()
            if not reported_ready and self.ready_event.is_set():
                reported_ready = True
                last_report = now
                report(self.delay_ms(), getattr(self.engine, "passMs", 0), self.dry)
            elif now - last_report > 2.0:
                last_report = now
                report(self.delay_ms(), getattr(self.engine, "passMs", 0), self.dry)

    def close(self, wait_fade=False):
        if wait_fade and self.started:
            self.writer_thread.join(timeout=0.5)
        try:
            self.play.stdin.close()  # avoid a broken-pipe traceback when the interpreter flushes it
        except Exception:  # noqa: BLE001
            pass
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
    ap.add_argument("--engine", default="auto", choices=["auto", "demucs", "demucs6", "center"])
    ap.add_argument("--block-ms", type=int, default=250)
    ap.add_argument("--cleanup", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--fallback", action="store_true")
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
    stem_state = {"gains": dict(DEFAULT_GAINS), "engine": None}
    if args.url:
        from wsClient import SimpleWS
        ws = SimpleWS(args.url, g_stop.is_set)
        ws.send_text(json.dumps({"type": "karaoke_hello", "pid": os.getpid(),
                                 "key": ws.key, "fallback": bool(args.fallback)}))

        def watch_ws():  # the widget went away or asked us to stop: undo the routing
            try:
                while not g_stop.is_set():
                    for raw in ws.poll_messages(0.5):
                        try:
                            msg = json.loads(raw)
                            if msg.get("type") == "stop":
                                g_stop.set()
                                return
                            if msg.get("type") == "stems" and isinstance(msg.get("gains"), dict):
                                for name, val in msg["gains"].items():
                                    if name in ALL_STEM_NAMES:
                                        try:
                                            stem_state["gains"][name] = max(0.0, min(2.0, float(val)))
                                        except (TypeError, ValueError):
                                            pass
                        except (ValueError, AttributeError):
                            pass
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
        stem_state["engine"] = engine
        if isinstance(engine, DemucsEngine):
            for n in engine.sources:
                stem_state["gains"].setdefault(n, 0.0 if n == "vocals" else 1.0)
            engine.gains = stem_state["gains"]  # shared dict: widget gains apply live
        if ws and isinstance(engine, DemucsEngine):
            def stem_telemetry():
                while not g_stop.is_set():
                    levels = engine.stem_levels
                    try:
                        with ws_lock:
                            ws.send_text(json.dumps(
                                {"type": "stem_energy",
                                 **{n: round(float(levels.get(n, 0.0)), 4) for n in engine.sources}}))
                    except Exception:  # noqa: BLE001
                        g_stop.set()
                        return
                    g_stop.wait(0.1)
            threading.Thread(target=stem_telemetry, daemon=True).start()
        if g_stop.is_set():
            return 0
        output = router.setup_sink(lambda: send("waiting", engine=engine.name,
                                                 sources=list(getattr(engine, "sources", [])),
                                                 fallback=bool(getattr(engine, "slow_fallback", False))))
        if not output or g_stop.is_set():
            return 0
        pipe = Pipeline(engine, output, router.follow)
        pipe.start()
        # Let parec/pacat attach before moving the player's stream so there is no spawn gap.
        g_stop.wait(0.05)
        if g_stop.is_set():
            return 0
        router.capture()
        log("engine %s, playing on %s" % (engine.name, "the default output" if router.follow else output))

        def report(delay_ms, pass_ms, dry):
            router.capture()
            router.guard_default()
            if delay_ms is None:  # nothing playing through yet
                delay_ms = (engine.lookahead + pipe.target) / RATE * 1000 + pipe.OUT_MS + pipe.IN_MS
            send("running", engine=engine.name, delayMs=round(delay_ms), passMs=round(pass_ms),
                 dropouts=dry, output=output, sources=list(getattr(engine, "sources", [])),
                 fallback=bool(getattr(engine, "slow_fallback", False)))
        pipe.run(report)
        return 0
    except Exception as e:  # noqa: BLE001
        log("error:", e)
        send("error", message=str(e))
        return 1
    finally:
        g_stop.set()
        if pipe:
            pipe.begin_fade_out()
            try:
                router.restore_streams(fade_ms=180)
            except Exception as e:  # noqa: BLE001 - best effort while exiting
                log("restore failed:", e)
            pipe.close(wait_fade=True)
        router.teardown()
        send("stopped")
        if ws:
            ws.close()


if __name__ == "__main__":
    sys.exit(main())
